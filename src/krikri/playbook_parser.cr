require "yaml"
require "./keyword_message"
require "./needle_lookup"
require "./unsafe_values"
require "./python_yaml_time"
require "./yaml_source_map"
require "./deprecation_hint"
require "./var_origin"
require "./module_registry"
require "./python_set_order"
require "./loop_resolver"
require "./python_module_runner"
require "./role_loader"
require "./argspec_validator"
require "./role_bool_keywords"
require "./port_keyword"
require "./play_keywords"
require "./throttle_value"
require "./strategy_retry_fallback"
require "./task_executor/error_block"
require "./vault"
require "./variable_substitutor"
require "./run_options"

require "./action_groups"
require "./collection_index"
require "./runtime_plugin_registry"

module Krikri
  # A `block:`'s own `when:` clauses as the tasks nested inside it - and the
  # tasks its dynamic includes load at run time - evaluate them. See
  # Task#block_inherited_when.
  record ResolvedTaskModule,
    as_written_module_name : String,
    resolved_module_name : String?,
    unavailable_module_name : String?,
    directive_module_unresolvable : Bool

  record TaskDeprecationInfo,
    task_collections : Array(String),
    directive_deprecation_spelling : String?,
    directive_deprecation_origin : String?,
    module_deprecation_spelling : String?

  record SelectedModule,
    module_name : String?,
    module_params : YAML::Any?,
    is_local_action : Bool,
    action_directive_form : Bool,
    mapping_module_origin : {Int32, Int32}?,
    templated_action_string : String?,
    templated_action_site : {String, Int32, Int32}?

  record BlockInheritedWhen,
    condition : String,
    conditions : Array(String),
    origins : Hash(String, {String, Int32, Int32})?

  # One literally-written task arg, kept with its YAML type for the typed
  # plugin `args` copy (issue #1758); `wire` is the post-parse params text
  # (staleness guard). value = native value when template-free; members =
  # flat-list member texts (#typed_plugin_param); container = templated dict/list.
  record LiteralParam,
    wire : String,
    value : JSON::Any? = nil,
    members : Array(String)? = nil,
    container : Bool = false

  # One boolean/choice keyword as a task sees it through the parent chain
  # (play, block, import line, its own mapping): *value* is the refused
  # text, or nil when the nearest writer's value is fine and so shadows an
  # unconvertible one further out. *origin* is the writer's value token,
  # nil when the task wrote it itself.
  record InheritedKeyword, value : String?, origin : {String, Int32, Int32}?

  # Keyword sub-structs extracted from Task (issue #3283): each family
  # keeps its fields/defaults in one place; Task's flat accessors delegate.
  class PortKeywords
    property value : Int32? = nil
    property expr : String? = nil
    property invalid : String? = nil
    property origin : {String, Int32, Int32}? = nil
    property inherited_value : Int32? = nil
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
    property inherited_origin : {String, Int32, Int32}? = nil
  end

  class TimeoutKeywords
    property value : Int64? = nil
    property expr : String? = nil
    property invalid : String? = nil
    property origin : {String, Int32, Int32}? = nil
    property inherited_value : Int64? = nil
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
    property inherited_origin : {String, Int32, Int32}? = nil
  end

  class IgnoreErrorsKeywords
    property? value : Bool = false
    property? explicit : Bool = false
    property expr : String?
    property invalid : String? = nil
    property? inherited_value : Bool = false
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
    property? inherited_set : Bool = false
  end

  class CheckModeKeywords
    property? value : Bool?
    property expr : String?
    property inherited_value : Bool? = nil
    property inherited_expr : String? = nil
    property invalid : String?
  end

  class DiffModeKeywords
    property? value : Bool?
    property expr : String?
    property inherited_value : Bool? = nil
    property inherited_expr : String? = nil
    property invalid : String?
  end

  class BecomeKeywords
    property? value : Bool = false
    property expr : String?
    property invalid : String? = nil
    property? explicit : Bool = false
    property? inherited_value : Bool = false
    property inherited_expr : String? = nil
    property user : String?
    property flags : String?
    property method : String?
    property inherited_user : String? = nil
    property inherited_flags : String? = nil
    property inherited_method : String? = nil
  end

  class LoopKeywords
    property items : Array(JSON::Any)?
    property items : Array(JSON::Any)?
    property? items_needs_flatten : Bool = false
    property fileglob : Array(String)?
    property file : Array(String)?
    property first_found : Array(String)?
    property? first_found_skip : Bool = false
    property? first_found_string_form : Bool = false
    property first_found_paths : Array(String)?
    property template_kind : String?
    property literal_kind : String?
    property template : String?
    property sequence_terms : Array(String)?
    property? sequence_scalar : Bool = false
    property sequence_type_error : String?
    property? template_array_wrapped : Bool = false
    property flattened : Array(JSON::Any)?
    property nested_sources : Array(String)?
    property together_sources : Array(String)?
    property dict_terms : JSON::Any?
    property subelements_list : String?
    property subelements_key : String?
    property subelements_literal : JSON::Any?
    property subelements_terms : Array(JSON::Any)?
    property? subelements_scalar : Bool = false
    property filetree : Array(String)?
    property lookup_plugin : String?
    property lookup_terms : Array(JSON::Any)?
    property? lookup_scalar : Bool = false
    property var : String?
    property inherited_item_fact : {String, Array(Array(String))}? = nil
    property label : String?
    property? extended : Bool = false
  end

  class IncludeVarsKeywords
    property file : String?
    property name : String?
    property hash_behaviour : String?
    property origin_key : String?
    property dir : String?
    property depth : String?
    property files_matching : String?
    property ignore_files : Array(String)?
    property ignore_unknown_extensions : Bool?
    property extensions : Array(String)?
    property? extensions_type_error : Bool = false
    property? ignore_files_string_deprecated : Bool = false
    property invalid_arg : String?
    property? mixed : Bool = false
    property file_type_error : String?
    property dir_type_error : String?
  end

  class IncludeRoleKeywords
    property name : String?
    property vars : Hash(String, JSON::Any)?
    property dir : String?
    property tasks_from : String?
    property vars_from : String?
    property defaults_from : String?
    property handlers_from : String?
    property collections : Array(String)?
    property default_collection : String?
    property name_origin : {Int32, Int32}?
    property loop_item_origins : Array({Int32, Int32})?
    property bool_failure : RoleBoolKeywords::Failure?
    property nonstring_name : JSON::Any?
    property args : Hash(String, JSON::Any)?
    property public : Bool?
    property public_tmpl : String?
    property allow_duplicates : Bool?
    property allow_duplicates_tmpl : String?
  end

  class ValidateArgumentSpecKeywords
    property c_options : Hash(String, JSON::Any)?
    property? c_auto_name : Bool = false
    property? c_inline : Bool = false
    property c_raw_options : String?
    property c_non_dict_type : String?
    property c_provided : Hash(String, JSON::Any)?
    property c_raw_provided : String?
    property c_non_dict_provided_type : String?
    property c_missing_args : Hash(String, JSON::Any)?
    property c_context : Hash(String, JSON::Any)?
    property c_spec_file : String?
    property? c_play : Bool = false
  end

  # Represents a single task in a playbook
  class Task
    property name : String
    property module_name : String
    # Keyword sub-struct for this family (issue #3283); the flat
    # accessors below delegate here so call sites keep their names.
    getter port_kw : PortKeywords = PortKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter timeout_kw : TimeoutKeywords = TimeoutKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter ignore_errors_kw : IgnoreErrorsKeywords = IgnoreErrorsKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter check_mode_kw : CheckModeKeywords = CheckModeKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter diff_mode_kw : DiffModeKeywords = DiffModeKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter become_kw : BecomeKeywords = BecomeKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter loop_kw : LoopKeywords = LoopKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter include_vars_kw : IncludeVarsKeywords = IncludeVarsKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter include_role_kw : IncludeRoleKeywords = IncludeRoleKeywords.new
    # Keyword sub-struct for this family (issue #3283); the flat
    getter validate_argument_spec_kw : ValidateArgumentSpecKeywords = ValidateArgumentSpecKeywords.new
    # The module spelling AS WRITTEN in the task source (before FQCN
    # resolution and before MODULE_ALIASES redirect) - Ansible's
    # "Unsupported parameters for (...) module" argument-validation error
    # echoes this spelling verbatim for non-delegating modules (bare
    # `lineinfile:` prints "(lineinfile)", the FQCN prints the FQCN), so
    # argspec validation needs it alongside the resolved module_name.
    # nil for tasks built outside the parser (defaults to module_name).
    property action_name : String?
    # The `collections:` scope this task's bare action name resolves
    # through: its own `collections:` keyword when written, else the
    # play's list plus the role's meta/main.yml declaration. Ansible's
    # action-plugin lookup consults exactly this scope before importing a
    # plugin (see CollectionIndex.action_plugin_in_scope?), which is
    # narrower than the module search that resolves the same bare name
    # against every installed collection. nil means unknown (a templated
    # action name, or a task built outside the parser) and keeps the
    # permissive modelling.
    property collection_scope : Array(String)? = nil
    # Set when the module name resolves to nothing shipped: a library/<name>.py
    # source (runs via the py_module runner) or a plain unimplemented module
    # (graceful per-task skip; recorded in reachable_unavailable_modules).
    property unavailable_module : String?
    # Ansible-core ships `import_playbook` as a doc-only stub module
    # (lib/ansible/modules/import_playbook.py: DOCUMENTATION and EXAMPLES
    # only, no code, no shebang). It is a play-level keyword only; a TASK
    # whose action is one of these spellings still RESOLVES as a module on
    # the controller (the loader finds the stub file), and the base action
    # plugin's _execute_module then dies on its shebang check - a per-task
    # failure "Task failed: module (X) is missing interpreter line" that
    # honors ignore_errors:, NOT the graceful unported-module skip the
    # rest of the unavailable_module flow gives (live-verified vs 2.19.11,
    # issue #762).
    IMPORT_PLAYBOOK_SPELLINGS = ["import_playbook", "ansible.builtin.import_playbook", "ansible.legacy.import_playbook"]

    # Pseudo-module names for parser-synthesized statement kinds that have
    # no real plugin (issue #3283): named once so predicates/constructions
    # cannot drift on spelling.
    BLOCK_MODULE                  = "_block"
    INCLUDE_TASKS_MODULE          = "_include_tasks"
    INCLUDE_ROLE_MODULE           = "_include_role"
    INCLUDE_VARS_MODULE           = "_include_vars"
    VALIDATE_ARGUMENT_SPEC_MODULE = "_validate_argument_spec"
    META_MODULE                   = "_meta"

    # True when this task's unavailable module is an import_playbook
    # spelling: the executor fails it like Ansible's stub-module shebang
    # check instead of skipping it (see IMPORT_PLAYBOOK_SPELLINGS above).
    def unavailable_import_playbook? : Bool
      unavailable_module.try { |name| IMPORT_PLAYBOOK_SPELLINGS.includes?(name) } || false
    end

    # A legacy `action:`/`local_action:` free-form directive whose module
    # name is itself a `{{ }}` template (`action: "{{ ansible_pkg_mgr }}
    # state=present name={{ item }}"`, jdauphant.intellij) can't resolve
    # at parse time - the raw free-form string is kept here and resolved
    # at execution (TaskExecutor#resolve_templated_action): the
    # substituted first token names the Ansible module, the rest re-parses
    # as its params. Deliberately distinct from unavailable_module: a
    # module name that is only resolvable at run time must FAIL the task
    # when it doesn't resolve (Ansible: "couldn't resolve
    # module/action 'x'"), never be skipped like an unknown module.
    property templated_action : String?
    # Where templated_action's module name was written (directive key + value
    # token position): post-validation tags fact reads there (live-verified vs
    # 2.21.6, issue #988). Position from the source map, not a text scan.
    property templated_action_site : {String, Int32, Int32}?
    # The module name resolve_templated_action rendered OUT of
    # templated_action, stamped on the shallow copy it returns - the
    # shared original task must keep the as-written template text, but
    # display/register decisions that key on the module (debug's
    # changed-stripping) run later against that original and need the
    # resolved spelling; they read it back off the task's result.
    property resolved_templated_name : String?
    # Whether the task's module argument was written as a bare STRING
    # (`raw: echo hi`) rather than a mapping (`raw: {cmd: echo hi}`): the
    # two end up with identical `params` (the string lands under `cmd` for
    # the command-style modules), but Ansible routes them differently -
    # a bare string always becomes the free-form module's `_raw_params`,
    # while a mapping only carries the keys it names. The executor's raw:
    # gate (see TaskExecutor#raw_missing_raw_params_failure) needs the
    # distinction: real's raw action reads ONLY `_raw_params`, so a
    # mapping-form raw without one crashes where the bare string runs.
    property? module_args_string_form : Bool = false
    # Keys merged from the sibling `args:` mapping. module_args_string_form?
    # is task-wide, but only the module's own free-form scalar is ONE
    # templating operation in ansible; each `args:` value is its own YAML
    # scalar and its own operation, so a fact read in `creates:` must not
    # share the free-form string's deprecation slot (issue #3002).
    property args_supplied_keys : Set(String) = Set(String).new

    def free_form_param?(key : String) : Bool
      module_args_string_form? && !args_supplied_keys.includes?(key)
    end

    # Legacy action:/local_action: whose name baked tables prove unresolvable:
    # real resolves lazily per host, so a reached task fails rc=2 (issues #666/#2836),
    # behind when:false an ordinary skip. Distinct from unavailable_module.
    property? unresolvable_directive_module : Bool = false
    # The as-written module name the failure message echoes.
    property unresolvable_directive_name : String?
    # The directive's module-name source token - playbook path plus
    # 1-based (line, column) - which real pins the chain's "caused by"
    # Origin at: the mapping form's own `module:` VALUE (6:17 in the
    # issue #666 repro), the string form's value token (the whole
    # `echo hi` scalar, 4:15 in issue #2836's repro), distinct from the
    # task-level Origin at the task's name line. nil without a source
    # map (the stanza is then omitted, never mislabeled).
    property unresolvable_directive_origin : {String, Int32, Int32}?
    # A static legacy action:/local_action: directive whose module name is
    # deprecated in ansible-core's own tables: real resolves that module
    # lazily per host at run time, so the console [DEPRECATION WARNING] must
    # wait for execution (an unreached or when:-skipped task prints none) and
    # carries the directive's module-name token as its Origin (issue #3195).
    # These hold the as-written spelling and the pre-rendered Origin block
    # for the executor's run-time emission.
    property directive_deprecation_spelling : String?
    property directive_deprecation_origin : String?
    # The name ansible's loader echoes in the load-time deprecation warning
    # and the result's `deprecations` entry for this task's module: the
    # as-written spelling for a tagged FQCN, but the bare name when an
    # ansible.legacy or collections-scope resolution rebuilt the name from
    # an untagged candidate. nil when the task has no load-time deprecation.
    property module_deprecation_spelling : String?
    property params : Hash(String, String)
    # The YAML-typed counterpart of #params, for the external-plugin
    # protocol's typed `args` copy (issue #1758). `params` is a
    # strings-only wire: a dict travels as JSON text and a list of
    # scalars as comma-joined text, so a plugin cannot tell `{k: v}`
    # from the STRING '{"k":"v"}', or `[x, y]` from `["x,y"]`. The
    # parser still has the original YAML value at hand, so it records it
    # here - see LiteralParam and PlaybookParser.literal_param_values.
    # nil when the task wrote no such argument.
    property literal_params : Hash(String, LiteralParam)?
    property vars : Hash(String, JSON::Any)
    # environment: - per-task env vars (Ansible keyword). Raw,
    # unsubstituted string values, same convention as `params` - the
    # executor substitutes them at run time and forwards the result to
    # the plugin, which applies them around its own shelled-out commands.
    property environment : Hash(String, String)?
    # Raw `{{ ... }}` string form of environment: (`environment:
    # "{{ proxy_env }}"`, ryandaniels.server_update_reboot's own apt/yum
    # tasks). Ansible accepts a single templated value here and
    # evaluates it to the env-var dict at task finalization - failing the
    # task when the referenced variable is undefined ("Error processing
    # keyword 'environment': 'proxy_env' is undefined"). The parser has
    # no vars context to resolve it against, so the raw text is stashed
    # here and the executor substitutes it strictly at run time.
    property environment_raw : String?
    # Environment layers from play + enclosing blocks, outermost first: environment:
    # is extend=True (innermost wins per variable). Snapshotted at parse time;
    # dict layers keep templates raw, string layers substituted at execution.
    property inherited_environment : Array(Hash(String, String) | String) = [] of Hash(String, String) | String
    # Source position of each #inherited_environment entry, layer for layer:
    # the env-var NAME mapped to the file and line its value token sits on.
    # Ansible templates the keyword's leaves as tagged YAML scalars, so a
    # top-level fact read inside one prints the INJECT_FACTS_AS_VARS block
    # Origin'd at THAT token - for a layer inherited from an enclosing block
    # that is the block's own `environment:` line, not the child task's
    # (lfit.python-install's block-level PATH, issue #2249). A layer with no
    # recorded origins (a string-form `environment:`, or a host without a
    # source map) leaves its reads silent rather than misattributing them.
    property inherited_environment_origins : Array(Hash(String, {String, Int32})) = [] of Hash(String, {String, Int32})
    # `no_log: true` - suppress this task's result detail. A SECURITY
    # control: keeps a password, token or key out of the log.
    property? no_log : Bool = false
    # Raw {{ }} text of a templated no_log: (parse-time guess defaults true - safe
    # for a secret, but masks failures); re-rendered in TaskExecutor#resolve_task_no_log.
    property no_log_expr : String?
    # Python truthiness of the RAW `no_log:` value (issue #1088): a quoted
    # "false" and ANY templated string are truthy, a literal false/0 is not.
    # Ansible records a when:-false loop item's result BEFORE no_log gets
    # post-validated, and its callback export censors that result on this
    # raw value - so `no_log: "{{ flag }}"` with flag false still censors,
    # which strips the item label and makes the default callback print
    # `(item=None)`. Separate from no_log?/no_log_expr because the plain
    # quoted-string spelling is neither one.
    property? no_log_raw_truthy : Bool = false
    # Python repr of a LITERAL no_log: value ansible's boolean() refuses
    # (`no_log: maybe`, `no_log: 2`) - issue #2922. Real post-validates
    # every task keyword before the module runs, so such a value fails the
    # task with "Error processing keyword 'no_log'" (and, per
    # update_result_no_log, masks the result and warns first) instead of
    # being read as "no" and dropped.
    property no_log_invalid : String? = nil
    # True when the task wrote its own `no_log:` (nearest scope wins over a
    # block's no_log: that its children inherit).
    property? no_log_explicit : Bool = false
    # What this statement's PARENTS provide and what it wrote itself. A
    # dynamic include hands its loaded tasks only the former (its own
    # keyword censors the statement alone); a static import_role: hands
    # them the latter when written.
    property no_log_parent_scope : NoLogScope? = nil
    property no_log_own_scope : NoLogScope? = nil
    property include_apply_no_log_scope : NoLogScope? = nil
    # `ignore_unreachable: true` - an unreachable host does not fail the
    # play at this task; it is reported, counted as ignored, and the host
    # carries on to the next task (which may itself be unreachable).
    property? ignore_unreachable : Bool = false
    # `throttle:` - cap how many hosts run this task at once, below the
    # run's own --forks. Kept in its as-written shape because real settles
    # the keyword at task DISPATCH, not at parse time, and an int() it
    # refuses there aborts the whole run - see ThrottleValue.
    property throttle_value : ThrottleValue = ThrottleValue::ABSENT
    # `remote_user:` at task scope - see Play#remote_user.
    property remote_user : String? = nil

    # `port:` at task scope - see Play#port. Parse-time inheritance has
    # already folded the nearest block/play value in when the task wrote
    # none (ansible's FieldAttribute chain), and a templated value keeps
    # its raw text in port_expr for execution-time rendering.
    def port : Int32?
      port_kw.value
    end

    def port=(value : Int32?)
      port_kw.value = value
    end

    def port_expr : String?
      port_kw.expr
    end

    def port_expr=(value : String?)
      port_kw.expr = value
    end

    # Raw text of a `port:` value real's int conversion refuses - the
    # executor fails the task with ansible's "could not be converted to
    # 'int'" keyword error when it runs (a skipped task never validates).
    def port_invalid : String?
      port_kw.invalid
    end

    def port_invalid=(value : String?)
      port_kw.invalid = value
    end

    # The file/line/col of the `port:` VALUE token that supplied the value
    # above - the task's own, or the enclosing block's/play's when
    # inherited. Real labels a port conversion failure's chain at that
    # token, and the child's own file need not contain one at all.
    def port_origin : {String, Int32, Int32}?
      port_kw.origin
    end

    def port_origin=(value : {String, Int32, Int32}?)
      port_kw.origin = value
    end

    # What the parent chain supplies when this task's own templated port:
    # resolves to omit; real's Base.post_validate_attribute resets to the
    # inherited value/default on AnsibleValueOmittedError.
    def inherited_port : Int32?
      port_kw.inherited_value
    end

    def inherited_port=(value : Int32?)
      port_kw.inherited_value = value
    end

    def inherited_port_expr : String?
      port_kw.inherited_expr
    end

    def inherited_port_expr=(value : String?)
      port_kw.inherited_expr = value
    end

    def inherited_port_invalid : String?
      port_kw.inherited_invalid
    end

    def inherited_port_invalid=(value : String?)
      port_kw.inherited_invalid = value
    end

    def inherited_port_origin : {String, Int32, Int32}?
      port_kw.inherited_origin
    end

    def inherited_port_origin=(value : {String, Int32, Int32}?)
      port_kw.inherited_origin = value
    end

    # `debugger:` at task scope - see Play#debugger.
    property debugger : String? = nil

    # `timeout:` - the per-task wall-clock limit in seconds (ansible-core's
    # TASK_TIMEOUT: the controller fails the task once it runs longer than
    # this). 0/absent means no limit. Templated values keep their raw
    # `{{ }}` text in timeout_expr and resolve per host at execution time,
    # the same deferred shape `become_expr`/`check_mode_expr` use.
    def timeout : Int64?
      timeout_kw.value
    end

    def timeout=(value : Int64?)
      timeout_kw.value = value
    end

    def timeout_expr : String?
      timeout_kw.expr
    end

    def timeout_expr=(value : String?)
      timeout_kw.expr = value
    end

    # Python repr of a LITERAL timeout: value ansible's int conversion
    # refuses (`timeout: abc`, `timeout: 1.5`) - issue #2922. Like
    # port_invalid, the task fails with ansible's "could not be converted
    # to 'int'" keyword error when it runs; a skipped task never validates.
    def timeout_invalid : String?
      timeout_kw.invalid
    end

    def timeout_invalid=(value : String?)
      timeout_kw.invalid = value
    end

    # The file/line/col of the `timeout:` VALUE token supplying the value
    # above - the task's own, or an enclosing block's/play's when inherited
    # (real labels a timeout conversion failure's chain at that token).
    def timeout_origin : {String, Int32, Int32}?
      timeout_kw.origin
    end

    def timeout_origin=(value : {String, Int32, Int32}?)
      timeout_kw.origin = value
    end

    # Parent-chain fallback when a templated timeout: resolves to omit
    # (real resets the FieldAttribute to its inherited/default value).
    def inherited_timeout : Int64?
      timeout_kw.inherited_value
    end

    def inherited_timeout=(value : Int64?)
      timeout_kw.inherited_value = value
    end

    def inherited_timeout_expr : String?
      timeout_kw.inherited_expr
    end

    def inherited_timeout_expr=(value : String?)
      timeout_kw.inherited_expr = value
    end

    def inherited_timeout_invalid : String?
      timeout_kw.inherited_invalid
    end

    def inherited_timeout_invalid=(value : String?)
      timeout_kw.inherited_invalid = value
    end

    def inherited_timeout_origin : {String, Int32, Int32}?
      timeout_kw.inherited_origin
    end

    def inherited_timeout_origin=(value : {String, Int32, Int32}?)
      timeout_kw.inherited_origin = value
    end

    # A LITERAL debugger: value outside ansible's fixed choice list -
    # issue #2922. Real's _post_validate_debugger refuses it before the
    # task runs.
    property debugger_invalid : String? = nil
    # Every value-checked keyword this task sees - see InheritedKeyword.
    property inherited_invalid : Hash(String, InheritedKeyword) = Hash(String, InheritedKeyword).new
    # Block- and task-scope `module_defaults:` - see Play#module_defaults.
    property module_defaults : Hash(String, Hash(String, String)) = Hash(String, Hash(String, String)).new
    # The merged `module_defaults` in force for this task's scope, stamped
    # by the apply_module_defaults post-pass (play defaults + every
    # enclosing block/task scope). Ansible's module_defaults context is a
    # RUNTIME stack, so it also covers tasks an `include_tasks:` loads at
    # run time - which no parse-time pass ever sees. The include sites
    # hand this to apply_module_defaults for the tasks they parse then
    # (agaffney.synology_dsm's wrapper block gives its included login.yml
    # the synology_dsm_api_request base_url, without which the plugin
    # falls back to localhost and the failure message diverges, issue
    # #399).
    property effective_module_defaults : Hash(String, Hash(String, String)) = Hash(String, Hash(String, String)).new
    # Where this task's own YAML mapping starts in its source file -
    # Ansible's task-level `Origin:` position (the first key of the
    # task mapping, e.g. `name` at column 5 of `  - name: x`). Sourced
    # from YamlSourceMap during parsing; line/col 0 = unknown (scan
    # failed or exotic structure), which suppresses origin-labeled error
    # output rather than mislabeling it.
    property source_file : String? = nil
    property source_line : Int32 = 0
    property source_col : Int32 = 0
    # ansible emits a task-level reserved-name warning from
    # VariableManager.get_vars - once the strategy actually reaches the
    # task, not while the playbook loads (issue #473: a load-time print
    # fires even for a task an earlier failure keeps from ever running).
    # The parse-time scan parks the text here; the executor prints it
    # just before the task's banner, or never when the play ends first.
    property pending_reserved_warning : String? = nil
    # The file/line/col of an import_tasks: line's own `when:` VALUE token
    # that was statically ANDed onto this task - the position real 2.19
    # points the conditional-failure chain's "caused by" Origin at for an
    # inlined task (the IMPORTING file, not the inlined task's own file,
    # where no `when:` exists to locate; Jooho.okd_prerequisites issue
    # #252). nil when the task carries no statically inherited import
    # when:, or when its own when: also contributed to the merged
    # condition.
    property inherited_when_origin : {String, Int32, Int32}? = nil
    # The import_tasks: line's when: clauses with each clause's source position,
    # on every inlined task: a failing import clause's Origin belongs in the
    # IMPORTING file (issue #328). Keys are the exact clause strings; nil if none.
    property imported_when_origins : Hash(String, {String, Int32, Int32})? = nil
    # A roles:/dependency when: clause's position, keyed by clause string (counterpart
    # of imported_when_origins): reads anchor at the DECLARING entry, deduped by
    # Origin (issue #1251). nil when no role-level when: contributed.
    property role_when_origins : Hash(String, {String, Int32, Int32})? = nil
    property when_condition : String?
    # Per-item strings of a list-form when:, strict-checked separately (ansible-core
    # 2.19; live-verified vs 2.19.4) - the joined `and` string would pass a
    # non-bool item silently. nil for non-multi-item when:; joined form stays primary.
    property when_condition_list : Array(String)?
    # when: clauses whose raw YAML was neither string nor bare bool, kept as text:
    # real type-checks first and fails "must be strings" (issue #2900) - stringifying
    # erased that. Bare true/false stays out (real evaluates it directly).
    property non_string_when_clauses : Array(String)?
    # Membership index for #non_string_when_clauses so merging stays
    # linear instead of `+`+`uniq` rescans on every merge (issue #3283).
    property non_string_when_clause_set : Set(String) = Set(String).new

    # A when: list merged from a block, import or roles: entry carries the
    # contributing statement's own refusals along with its clauses - real
    # evaluates the merged chain per clause, so the type refusal belongs to
    # the clause wherever it was written.
    def add_non_string_when_clauses(clauses : Array(String)?) : Nil
      return unless clauses
      list = (@non_string_when_clauses ||= [] of String)
      clauses.each do |clause|
        next unless non_string_when_clause_set.add?(clause)
        list << clause
      end
    end

    # The `when:` an `import_playbook:` entry carried, stamped onto each
    # play it splices in. real's PlaybookInclude stores it as the play's
    # `_included_conditional`; PlayIterator copies that onto the implicit
    # Gathering Facts task as well as prepending it to every top-level
    # block, so a false condition skips fact gathering too (live-verified
    # vs 2.21.6: `when: false` over a child with default gathering prints
    # a `skipping:` line for Gathering Facts too). The executor's gather
    # path reads this off the play's tasks/handlers - it is constructed
    # from the play's flattened lists, never from the Play object itself.
    property included_play_when : Array(String)?
    # Clauses a block: contributes via Ansible's PARENT CHAIN (reaches dynamic-include
    # children too; live-verified vs 2.21.6, issue #990), incl. static-import/roles:
    # entries (#2498). The include statement's own when: is excluded; origins map
    # each clause to its block token.
    property block_inherited_when : BlockInheritedWhen?
    # The "Conditionals should not be surrounded by templating delimiters"
    # block each whole-template `when:` clause of a `block:` raises, keyed by
    # the clause text. A block's condition is only PRE-evaluated here, while
    # real evaluates it on the children - after the first child's banner - so
    # the pre-evaluation records the block and the skip path replays it
    # beside that clause's fact block (issue #2344).
    property block_when_delimiters_deprecations : Hash(String, String)?
    property register : String?
    property notify : Array(String)?
    # Ansible's handler `listen:` accepts a single topic string OR a
    # list of topics (CVi.thanos's own handlers/main.yml listens on three
    # at once, round 811339) - same single-string-or-list shape as
    # `notify:` above, parsed identically. nil when absent.
    property listen : Array(String)?

    def ignore_errors? : Bool
      ignore_errors_kw.value?
    end

    def ignore_errors=(value : Bool)
      ignore_errors_kw.value = value
    end

    # Whether the task WROTE its own ignore_errors: (vs inheriting the
    # default) - block: children inherit the block's value only when they
    # define none of their own, and without this marker an explicit
    # `ignore_errors: false` on a child is indistinguishable from the
    # default false, so the block's value would clobber it either way.
    def ignore_errors_explicit? : Bool
      ignore_errors_kw.explicit?
    end

    def ignore_errors_explicit=(value : Bool)
      ignore_errors_kw.explicit = value
    end

    # Raw `{{ ... }}` text when ignore_errors: is a templated expression
    # rather than a literal boolean (`dj-wasabi.telegraf`'s own
    # `ignore_errors: "{{ ansible_check_mode }}"`, whose parse-time
    # fallback guess below is wrong on Ansible runs - see
    # TaskExecutor#resolve_task_ignore_errors, which re-renders this
    # against live vars (ansible_check_mode is bound there) and
    # overrides the guess, the same deferred-evaluation shape
    # check_mode_expr/become_expr use).
    def ignore_errors_expr : String?
      ignore_errors_kw.expr
    end

    def ignore_errors_expr=(value : String?)
      ignore_errors_kw.expr = value
    end

    # Python repr of a LITERAL ignore_errors: value ansible's boolean()
    # refuses (`ignore_errors: maybe`, `ignore_errors: 2`) - issue #2922.
    # Real post-validates it with the rest of the keywords before the
    # module runs, so the task fails instead of running with the value
    # silently read as "no".
    def ignore_errors_invalid : String?
      ignore_errors_kw.invalid
    end

    def ignore_errors_invalid=(value : String?)
      ignore_errors_kw.invalid = value
    end

    # Parent-chain fallback when this task's own templated ignore_errors:
    # resolves to omit - real keeps the inherited value instead of the
    # parse-time guess.
    def inherited_ignore_errors? : Bool
      ignore_errors_kw.inherited_value?
    end

    def inherited_ignore_errors=(value : Bool)
      ignore_errors_kw.inherited_value = value
    end

    def inherited_ignore_errors_expr : String?
      ignore_errors_kw.inherited_expr
    end

    def inherited_ignore_errors_expr=(value : String?)
      ignore_errors_kw.inherited_expr = value
    end

    def inherited_ignore_errors_invalid : String?
      ignore_errors_kw.inherited_invalid
    end

    def inherited_ignore_errors_invalid=(value : String?)
      ignore_errors_kw.inherited_invalid = value
    end

    def inherited_ignore_errors_set? : Bool
      ignore_errors_kw.inherited_set?
    end

    def inherited_ignore_errors_set=(value : Bool)
      ignore_errors_kw.inherited_set = value
    end

    # ignore_errors: for failures BEFORE keyword post-validation (when:/loop-source
    # errors): only a literal bool counts (strategy's isinstance guard; issue #1227),
    # never a re-rendered template - those failures never reach post-validation.
    def ignore_errors_before_keyword_templating? : Bool
      ignore_errors_expr.nil? && ignore_errors?
    end

    def check_mode? : Bool?
      check_mode_kw.value?
    end

    def check_mode=(value : Bool?)
      check_mode_kw.value = value
    end

    # Raw `{{ ... }}` text when check_mode: is a templated expression
    # rather than a literal boolean - same deferred-evaluation shape
    # `become_expr` uses, and evaluated in TaskExecutor#
    # resolve_task_check_mode against live vars.
    def check_mode_expr : String?
      check_mode_kw.expr
    end

    def check_mode_expr=(value : String?)
      check_mode_kw.expr = value
    end

    # Parent-chain fallback when this task's own templated check_mode:
    # resolves to omit (real resets to the inherited value/default).
    def inherited_check_mode : Bool?
      check_mode_kw.inherited_value
    end

    def inherited_check_mode=(value : Bool?)
      check_mode_kw.inherited_value = value
    end

    def inherited_check_mode_expr : String?
      check_mode_kw.inherited_expr
    end

    def inherited_check_mode_expr=(value : String?)
      check_mode_kw.inherited_expr = value
    end

    def diff_mode? : Bool?
      diff_mode_kw.value?
    end

    def diff_mode=(value : Bool?)
      diff_mode_kw.value = value
    end

    # Raw `{{ ... }}` text when diff: is a templated expression rather
    # than a literal boolean - same deferred-evaluation shape
    # check_mode_expr uses, resolved against live vars at execution time
    # (TaskExecutor#resolve_task_diff_mode).
    def diff_mode_expr : String?
      diff_mode_kw.expr
    end

    def diff_mode_expr=(value : String?)
      diff_mode_kw.expr = value
    end

    # Parent-chain fallback when this task's own templated diff: resolves
    # to omit (real resets the attribute to its inherited value/default,
    # the same set_to_context path check_mode takes - issue #3292).
    def inherited_diff_mode : Bool?
      diff_mode_kw.inherited_value
    end

    def inherited_diff_mode=(value : Bool?)
      diff_mode_kw.inherited_value = value
    end

    def inherited_diff_mode_expr : String?
      diff_mode_kw.inherited_expr
    end

    def inherited_diff_mode_expr=(value : String?)
      diff_mode_kw.inherited_expr = value
    end

    # Raw text of a task-level `check_mode:`/`diff:` literal that ansible's
    # boolean() post-validation refuses (issue #735: `diff: banana`,
    # `diff: 2`). Real fails the TASK with "Error processing keyword
    # 'diff': The value 'banana' could not be converted to 'bool'." at
    # keyword-validation time. Recorded here instead of raising at parse
    # time so play/block/include-apply scopes keep their lenient behavior,
    # and the executor can fail the task with the same keyword-failure
    # shape become:'s non-bool error uses.
    def check_mode_invalid : String?
      check_mode_kw.invalid
    end

    def check_mode_invalid=(value : String?)
      check_mode_kw.invalid = value
    end

    def diff_mode_invalid : String?
      diff_mode_kw.invalid
    end

    def diff_mode_invalid=(value : String?)
      diff_mode_kw.invalid = value
    end

    def become? : Bool
      become_kw.value?
    end

    def become=(value : Bool)
      become_kw.value = value
    end

    # Raw `{{ ... }}` text when become: is a templated expression rather
    # than a literal boolean (ansible-community.ansible-vault's own
    # `become: "{{ vault_privileged_install }}"`, defaulting false).
    # `become` above still holds a best-effort parse-time guess (used as
    # a fallback if this can't be rendered for some reason), but the
    # executor re-renders and overrides it at execution time, once real
    # host/role vars are available - parse time never has that context.
    def become_expr : String?
      become_kw.expr
    end

    def become_expr=(value : String?)
      become_kw.expr = value
    end

    # Raw text of a become: value ansible's boolean() refuses - whether the
    # task wrote it or inherited it from the play's own become: (or an
    # enclosing block/import line). Real post-validates the keyword before
    # any action plugin runs, so an unconvertible value fails every task it
    # reaches (issue #1497).
    def become_invalid : String?
      become_kw.invalid
    end

    def become_invalid=(value : String?)
      become_kw.invalid = value
    end

    # Whether the task wrote its own become: - a play/block/import value
    # only reaches the tasks that did not.
    def become_explicit? : Bool
      become_kw.explicit?
    end

    def become_explicit=(value : Bool)
      become_kw.explicit = value
    end

    # Parent-chain fallback when a task-level templated become-family
    # keyword resolves to omit - real resets the attribute to the
    # inherited value/default on AnsibleValueOmittedError.
    def inherited_become? : Bool
      become_kw.inherited_value?
    end

    def inherited_become=(value : Bool)
      become_kw.inherited_value = value
    end

    def inherited_become_expr : String?
      become_kw.inherited_expr
    end

    def inherited_become_expr=(value : String?)
      become_kw.inherited_expr = value
    end

    def become_user : String?
      become_kw.user
    end

    def become_user=(value : String?)
      become_kw.user = value
    end

    # Raw `become_flags:` keyword text (Ansible appends it to the sudo
    # become plugin's fixed argument set); templating happens at execution
    # time, like become_user's.
    def become_flags : String?
      become_kw.flags
    end

    def become_flags=(value : String?)
      become_kw.flags = value
    end

    # Raw `become_method:` keyword text - the become PLUGIN ansible picks
    # (default `sudo`), which decides the whole escalation command line.
    # Templated per host at execution time, like become_user's.
    def become_method : String?
      become_kw.method
    end

    def become_method=(value : String?)
      become_kw.method = value
    end

    def inherited_become_user : String?
      become_kw.inherited_user
    end

    def inherited_become_user=(value : String?)
      become_kw.inherited_user = value
    end

    def inherited_become_flags : String?
      become_kw.inherited_flags
    end

    def inherited_become_flags=(value : String?)
      become_kw.inherited_flags = value
    end

    def inherited_become_method : String?
      become_kw.inherited_method
    end

    def inherited_become_method=(value : String?)
      become_kw.inherited_method = value
    end

    # The file/line/col of become-family keyword VALUE tokens this task
    # did not write itself but took from an ambient default - an
    # import_tasks: line's become:/become_user:/become_flags: (see
    # Play#inherited_keyword_origins). ansible labels a keyword-templating
    # failure's "caused by" Origin at the line that actually wrote the
    # value, so an inlined task failing on an inherited `become_user: "{{
    # vino_user }}"` points at the importing file's token, not at its own
    # mapping (issue #1213).
    property inherited_keyword_origins : Hash(String, {String, Int32, Int32})? = nil

    # Records an inherited keyword value's source token (issue #3283:
    # this map is the generic keyword-origin map, not become's alone).
    # Mutates in place - the dup-then-set dance at every call site was
    # only guarding against aliasing a map the parser still owned, and
    # callers that copy a task's map (executor include paths) dup first.
    def record_keyword_origin(keyword : String, origin : {String, Int32, Int32}) : Nil
      origins = (@inherited_keyword_origins ||= Hash(String, {String, Int32, Int32}).new)
      origins[keyword] = origin
    end

    property tags : Array(String)
    # Tags inherited from outside the task (play/block/roles:/import_*), written by
    # TagFilter at every selection point; dynamic-include children inherit these
    # plus apply: tags, never the statement's own tags (live-verified vs 2.19.11).
    property inherited_tags : Array(String)
    # True for tasks loaded from a HANDLER (and for everything such a
    # load nests further down): Ansible never tag-filters handlers or
    # anything a handler includes - a `never`-tagged handler runs when
    # notified under a plain invocation, and an inner `never` task in a
    # handler's include_tasks: file ran under --tags zzz (live-verified
    # vs 2.19.11). Set at the handler include path and propagated by the
    # executor's runtime filter so nested includes stay exempt.
    property? tag_exempt : Bool = false

    def loop : Array(JSON::Any)?
      loop_kw.items
    end

    def loop=(value : Array(JSON::Any)?)
      loop_kw.items = value
    end

    # Loop items already resolved at parse time (loop:, with_items:,
    # with_dict:, with_nested:, with_sequence:, with_indexed_items:).
    def loop_items : Array(JSON::Any)?
      loop_kw.items
    end

    def loop_items=(value : Array(JSON::Any)?)
      loop_kw.items = value
    end

    # True only when loop_items came from a literal with_items: array
    # (not loop:, which has no such behavior). Ansible's with_items:
    # implicitly applies flatten(levels=1) across ALL rendered elements -
    # `with_items: ["{{ list_a }}", "{{ list_b }}"]` where each renders to
    # its own list yields one iteration per INNER element (list_a's items
    # then list_b's items), not one iteration per outer element holding a
    # whole list as `item`. Found via nicolai86.prepare-release's own
    # `with_items: ["{{ default_directories }}", "{{ directories }}"]`.
    def loop_items_needs_flatten? : Bool
      loop_kw.items_needs_flatten?
    end

    def loop_items_needs_flatten=(value : Bool)
      loop_kw.items_needs_flatten = value
    end

    # with_fileglob patterns, resolved at execution time (needs {{ vars }}
    # substitution and filesystem access, neither available at parse time).
    def loop_fileglob : Array(String)?
      loop_kw.fileglob
    end

    def loop_fileglob=(value : Array(String)?)
      loop_kw.fileglob = value
    end

    # with_file: entries - unlike with_fileglob (a pattern to match
    # filenames), each entry names a specific file whose CONTENT becomes
    # `item` (Ansible's `file` lookup plugin). Resolved at execution
    # time for the same reasons as loop_fileglob (needs {{ vars }}
    # substitution and filesystem access, plus role_path for a relative
    # entry - conventionally searched under the role's own files/ dir).
    def loop_file : Array(String)?
      loop_kw.file
    end

    def loop_file=(value : Array(String)?)
      loop_kw.file = value
    end

    # with_first_found candidate paths, resolved at execution time for the
    # same reasons as loop_fileglob. Unlike a glob this yields at most one
    # item - the first candidate that exists. loop_first_found_skip is the
    # `skip: true` form, which makes "none of them exist" a skipped task
    # rather than an error.
    def loop_first_found : Array(String)?
      loop_kw.first_found
    end

    def loop_first_found=(value : Array(String)?)
      loop_kw.first_found = value
    end

    def loop_first_found_skip? : Bool
      loop_kw.first_found_skip?
    end

    def loop_first_found_skip=(value : Bool)
      loop_kw.first_found_skip = value
    end

    # true only for the scalar string form (`with_first_found: "{{ var }}"`
    # - parse_first_found wraps it into a one-element list, so the executor
    # couldn't otherwise tell it apart from a one-element literal list).
    # The distinction decides WHERE the undefined-ness of a reference is
    # surfaced: Ansible templates the keyword's own value strictly
    # (a scalar `{{ undefined_var }}` source fails the task), but hands a
    # literal list's candidate strings to the first_found lookup plugin,
    # which templates each term leniently - an undefined reference inside a
    # list candidate renders to nothing and just never matches a file.
    def loop_first_found_string_form? : Bool
      loop_kw.first_found_string_form?
    end

    def loop_first_found_string_form=(value : Bool)
      loop_kw.first_found_string_form = value
    end

    # with_first_found:'s own paths: sub-key (as opposed to the
    # lookup('first_found', {files:, paths:})/query() function-call
    # idiom, which already threads paths: through via evaluate_first_found
    # since it goes through a raw hash, not this dedicated keyword parser).
    def loop_first_found_paths : Array(String)?
      loop_kw.first_found_paths
    end

    def loop_first_found_paths=(value : Array(String)?)
      loop_kw.first_found_paths = value
    end

    # loop:/with_items:/with_dict:/with_nested:/with_indexed_items: given as
    # a Jinja variable reference ("{{ some_var }}") rather than a literal
    # inline list/dict. Unresolvable at parse time since the YAML value is
    # just a scalar string until the variable context exists, so the raw
    # source keyword and template string are carried for the executor to
    # resolve at execution time (mirrors loop_fileglob).
    def loop_template_kind : String?
      loop_kw.template_kind
    end

    def loop_template_kind=(value : String?)
      loop_kw.template_kind = value
    end

    # Which keyword carried a LITERAL loop list (`loop:` vs `with_items:`).
    # loop_template_kind only marks loop sources that need templating, but
    # the executor's undefined-item Origin reporting must still land under
    # the keyword that actually holds the failing list element - ansible
    # reports `with_items:` there, not its generic `loop:` default
    # (live-verified vs 2.19.11, issue #228).
    def loop_literal_kind : String?
      loop_kw.literal_kind
    end

    def loop_literal_kind=(value : String?)
      loop_kw.literal_kind = value
    end

    def loop_template : String?
      loop_kw.template
    end

    def loop_template=(value : String?)
      loop_kw.template = value
    end

    # with_sequence:'s term list, resolved at execution time. The loop form
    # is a query() over the sequence lookup, so real interpolates the terms
    # and runs the plugin's argument parsing per host; carrying the list
    # (one term per YAML sequence element) lets the executor report the
    # plugin's refusals as TASK failures (issue #2804).
    def loop_sequence_terms : Array(String)?
      loop_kw.sequence_terms
    end

    def loop_sequence_terms=(value : Array(String)?)
      loop_kw.sequence_terms = value
    end

    # True when those terms came from the SCALAR source form. Real templates
    # a scalar source with resolve_to_container, so a template resolving to a
    # list becomes the plugin's term list; a list element resolving to a list
    # stays ONE list term (and is refused as such) - two different shapes.
    def loop_sequence_scalar? : Bool
      loop_kw.sequence_scalar?
    end

    def loop_sequence_scalar=(value : Bool)
      loop_kw.sequence_scalar = value
    end

    # Set when a with_sequence term is not TEXT at all (`with_sequence: 5`
    # is a tagged int to real): the plugin's TypeError, already worded,
    # is raised at execution time.
    def loop_sequence_type_error : String?
      loop_kw.sequence_type_error
    end

    def loop_sequence_type_error=(value : String?)
      loop_kw.sequence_type_error = value
    end

    # True only for the one-element-array template form, which leniently flattens
    # a scalar resolution to one item; the direct scalar form hard-fails on
    # non-list resolution (live-verified vs 2.19.12, round174 11a/11c).
    def loop_template_array_wrapped? : Bool
      loop_kw.template_array_wrapped?
    end

    def loop_template_array_wrapped=(value : Bool)
      loop_kw.template_array_wrapped = value
    end

    # with_community.general.flattened sources, kept as their raw task
    # values. Each is ordinarily a `{{ some_list_var }}` reference to a
    # list; like loop_fileglob/loop_first_found they can only be resolved at
    # execution time once the variable context exists, so the parser stores
    # them verbatim and TaskExecutor flattens the resolved lists. A literal
    # nested list term (`with_flattened: [[1,2], [3]]`) keeps its YAML
    # shape because the flattened lookup RECURSES into it - flattening the
    # serialized "[1, 2]" text instead bound two strings as loop items
    # where real iterates 1, 2, 3 (issue #2757).
    def loop_flattened : Array(JSON::Any)?
      loop_kw.flattened
    end

    def loop_flattened=(value : Array(JSON::Any)?)
      loop_kw.flattened = value
    end

    # Templated with_nested: sources as raw strings (literal sub-arrays as JSON):
    # factor sizes are only knowable at run time, resolved by
    # TaskExecutor#resolve_loop_nested (cf. loop_flattened).
    def loop_nested_sources : Array(String)?
      loop_kw.nested_sources
    end

    def loop_nested_sources=(value : Array(String)?)
      loop_kw.nested_sources = value
    end

    # with_together: given as an array whose entries include `{{ ... }}`
    # -templated scalars (the classic `with_together: ["{{ users }}",
    # "{{ groups }}"]` shape, manala.accounts's own manala_accounts_users
    # pairing). Same defer-until-runtime design as loop_nested_sources
    # right above: the zip's row count is only knowable once the variable
    # context exists (a source var's real length, including zero - the
    # role defaults both to empty lists), so the raw source strings are
    # kept here and resolved + zipped by TaskExecutor#resolve_loop_together.
    def loop_together_sources : Array(String)?
      loop_kw.together_sources
    end

    def loop_together_sources=(value : Array(String)?)
      loop_kw.together_sources = value
    end

    # with_dict: given as a LIST whose elements are not all dictionaries.
    # The list is the dict lookup plugin's own terms, and a non-Mapping term
    # fails the task at runtime with that lookup's type refusal (a shaped
    # [ERROR] block only the executor can emit), so an all-dictionary list
    # resolves at parse time but this shape keeps the raw terms for
    # TaskExecutor#resolve_loop_dict_terms, like loop_nested_sources's
    # defer-until-runtime design.
    def loop_dict_terms : JSON::Any?
      loop_kw.dict_terms
    end

    def loop_dict_terms=(value : JSON::Any?)
      loop_kw.dict_terms = value
    end

    # with_subelements: the raw list template (usually a `{{ registered_var
    # .results }}` reference) and the subelement key. Both kept verbatim and
    # resolved at execution time once the variable context + registered vars
    # exist.
    def loop_subelements_list : String?
      loop_kw.subelements_list
    end

    def loop_subelements_list=(value : String?)
      loop_kw.subelements_list = value
    end

    def loop_subelements_key : String?
      loop_kw.subelements_key
    end

    def loop_subelements_key=(value : String?)
      loop_kw.subelements_key = value
    end

    # The first term when it was written as an inline list/dict literal
    # (`with_subelements: [[{name: a, sub: [x]}], sub]`). Ansible hands an
    # untemplated term to the lookup unchanged, and a list or dict is legal
    # input there - only a scalar is refused. The string form above loses
    # the container shape (safe_yaml_to_string renders it as a repr), so the
    # parsed value is kept here for the executor to iterate directly.
    def loop_subelements_literal : JSON::Any?
      loop_kw.subelements_literal
    end

    def loop_subelements_literal=(value : JSON::Any?)
      loop_kw.subelements_literal = value
    end

    # Every lookup TERM the keyword's value supplies, in order and with its
    # YAML shape: a YAML sequence gives one term per element, any other value
    # is ONE term. Kept whole because ansible templates each term and hands
    # the list to the subelements plugin, whose own arity and type refusals
    # are the errors it reports - a source that omits the subkey must reach
    # the plugin, not fall out of the loop machinery as a non-loop run
    # (issue #2830).
    def loop_subelements_terms : Array(JSON::Any)?
      loop_kw.subelements_terms
    end

    def loop_subelements_terms=(value : Array(JSON::Any)?)
      loop_kw.subelements_terms = value
    end

    # A non-sequence source is resolved as ONE whole template expression
    # before it becomes a term list (templar.resolve_to_container), so
    # `"{{ [parents, 'key'] }}"` is the plugin's two terms while
    # `"{{ parents }}"` is one list term and is refused. A YAML sequence is
    # never resolved that way, so its elements stay separate terms even when
    # one renders to a list.
    def loop_subelements_scalar? : Bool
      loop_kw.subelements_scalar?
    end

    def loop_subelements_scalar=(value : Bool)
      loop_kw.subelements_scalar = value
    end

    # with_community.general.filetree sources - the directories to walk,
    # kept as their raw ({{ }}-unsubstituted) strings since a source is
    # ordinarily `{{ role_path }}/templates/<something>` and can only be
    # resolved at execution time once the variable context exists. See
    # FiletreeLookup for the real lookup-plugin semantics the executor's
    # resolve_loop_filetree hands these to.
    def loop_filetree : Array(String)?
      loop_kw.filetree
    end

    def loop_filetree=(value : Array(String)?)
      loop_kw.filetree = value
    end

    # Any OTHER legacy `with_<lookup>:` source (with_url:, with_lines:,
    # with_env:, with_pipe:, ...) - Ansible treats ANY with_-prefixed
    # task key as a loop keyword equivalent to
    # `loop: "{{ lookup('<plugin>', <terms>, wantlist=True) }}"`, with the
    # terms templated first. Kept raw (plugin name + term list) and
    # resolved at execution time by TaskExecutor#resolve_loop_lookup;
    # without this the keyword silently fell through as an unrecognized
    # task key and the task ran exactly ONCE with the loop variable
    # unbound ("'sha_url_item' is undefined" - lean_delivery.
    # solr_standalone's sha512 fetch).
    def loop_lookup_plugin : String?
      loop_kw.lookup_plugin
    end

    def loop_lookup_plugin=(value : String?)
      loop_kw.lookup_plugin = value
    end

    def loop_lookup_terms : Array(JSON::Any)?
      loop_kw.lookup_terms
    end

    def loop_lookup_terms=(value : Array(JSON::Any)?)
      loop_kw.lookup_terms = value
    end

    # The keyword's value was not a YAML sequence: only then does a list the
    # term resolves to supply the lookup's terms itself.
    def loop_lookup_scalar? : Bool
      loop_kw.lookup_scalar?
    end

    def loop_lookup_scalar=(value : Bool)
      loop_kw.lookup_scalar = value
    end

    # loop_control.loop_var - the variable name the loop item is exposed
    # under (Ansible default "item"). Roles like dev-sec os_hardening set
    # `loop_control: { loop_var: mount }` so an include_tasks/loop can refer
    # to `mount.path`, `mount.owner`, etc. rather than always `item`. Kept
    # verbatim and resolved at execution time; nil means the default "item".
    def loop_var : String?
      loop_kw.var
    end

    def loop_var=(value : String?)
      loop_kw.var = value
    end

    # The deprecation tag on the loop item a looped include_tasks: loaded
    # this task from: the loop variable name and the key/index paths whose
    # values are a top-level fact's own value. propagate_include_loop_binding
    # copies the already-rendered item into Task#vars so the included task
    # can read it; without the tag riding along, a read inside the included
    # file resolved plain data and printed no INJECT_FACTS_AS_VARS block
    # (issue #3019).
    def inherited_loop_item_fact : {String, Array(Array(String))}?
      loop_kw.inherited_item_fact
    end

    def inherited_loop_item_fact=(value : {String, Array(Array(String))}?)
      loop_kw.inherited_item_fact = value
    end

    # loop_control.index_var: exposes the zero-based loop index under this name
    # for results[index] lookups against the current item.
    property index_var : String?

    # loop_control.label - what the per-item result line shows instead of
    # the raw item, e.g. `label: "{{ item.name }}"` to keep a big dict
    # out of the output.
    def loop_label : String?
      loop_kw.label
    end

    def loop_label=(value : String?)
      loop_kw.label = value
    end

    # loop_control.extended - exposes the `ansible_loop` dict (index,
    # first/last, allitems, nextitem/previtem, ...) for the iteration.
    def loop_extended? : Bool
      loop_kw.extended?
    end

    def loop_extended=(value : Bool)
      loop_kw.extended = value
    end

    # until: / retries: / delay: - retry a task until a condition passes.
    property until_condition : String?
    property retries : Int32
    property delay : Float64
    # retries:/delay: given as Jinja templates (collivier.xtesting does
    # retries: "{{ ((jenkins_wait | int) / 5) | int }}") cannot become a
    # number at parse time: real ansible templates both per task against
    # the task's own vars, so the raw string is kept for run_until_retries
    # to resolve and the numeric properties above only hold the implicit
    # defaults (3/5) for that case.
    property retries_template : String?
    property delay_template : String?
    # Whether the task WROTE `retries:` at all (either form). `retries` is
    # always populated (with ansible's implicit 3) so it cannot tell a
    # written keyword from the default - and a written `retries:` alone
    # puts the task in an attempt loop, with `not failed` standing in for
    # a missing `until:` (task_executor.py's `self._task.until or [not
    # utr.failed]`).
    property? retries_explicit : Bool = false
    # changed_when: / failed_when: - override the module's own changed/failed
    # verdict with a condition evaluated against the task's result (accessible
    # via its own register: name, same as any other post-task condition; a
    # bare literal like "false" needs no register: at all). Same string/eval
    # pipeline as when_condition/until_condition: substituted for {{ }}
    # expressions, then handed to ConditionalEvaluator.
    property changed_when : String?
    property failed_when : String?
    # delegate_to: - run this task's actual module/connection against a
    # different host than the one the play is iterating (e.g. "localhost"),
    # while variables/facts/register/stats still belong to the original
    # host. May be templated ({{ vars }}), so kept as a raw string and
    # resolved at execution time (same reasoning as include_file).
    property delegate_to : String?
    # connection: - overrides the connection plugin for just this task
    # (almost always "local"), independent of delegate_to: - it changes
    # HOW the task's module runs (locally on the controller vs. over
    # SSH), not WHICH host's vars/facts/register apply (that's still
    # delegate_to:'s job). robertdebock.backup's own "Create backup_
    # directory" (writes to the controller's filesystem while still
    # being attributed to the current host's own inventory_hostname)
    # uses exactly this combination: connection: local, no delegate_to:.
    property connection : String?
    # delegate_facts: - when true alongside delegate_to:, a module's
    # returned ansible_facts (set_fact:, fact-gathering modules) attach to
    # the delegate_to: target's own hostvars instead of the delegating
    # host's - Ansible's own documented meaning ("apply facts to a
    # delegated host instead of the inventory_hostname"). register: is
    # unaffected either way (always attaches to the delegating host).
    property? delegate_facts : Bool
    # run_once: - only actually execute this task for the first host in
    # the play; later hosts skip it outright (no output/stats), same as
    # Ansible.
    property? run_once : Bool
    # Raw text of a run_once: value ansible's boolean() refuses - whether
    # the task wrote it or inherited it from the play's own run_once:
    # (issue #1444). Real post-validates the keyword with boolean() at
    # execution time, so an unconvertible value fails the first task that
    # actually runs.
    property run_once_invalid : String? = nil
    # Whether the task wrote its own run_once: - a play-level value only
    # reaches the tasks that did not.
    property? run_once_explicit : Bool = false
    # Raw templated run_once: expression - linear's strategy templates it
    # before the task banner, and an Omit result raises
    # AnsibleValueOmittedError instead of being a boolean.
    property run_once_expr : String? = nil
    # any_errors_fatal: - abort the play for ALL hosts once one host fails
    # this task (the play-level value is inherited by each task).
    property? any_errors_fatal : Bool = false
    # Raw text of an any_errors_fatal: value ansible's boolean() refuses -
    # whether the task wrote it or inherited it from the play's own
    # any_errors_fatal: (issue #1465). Real post-validates the keyword with
    # boolean() when each task (handlers included) runs, so an
    # unconvertible value fails every task it reaches.
    property any_errors_fatal_invalid : String? = nil
    # Whether the task wrote its own any_errors_fatal: - a play-level value
    # only reaches the tasks that did not.
    property? any_errors_fatal_explicit : Bool = false
    # Raw templated any_errors_fatal: expression - templated by the linear
    # strategy after the task banner, with the same Omit-scalar refusal.
    property any_errors_fatal_expr : String? = nil
    # async: / poll: - run the module in the background (as a detached OS
    # process, not a Fiber, so it outlives the poll loop) up to async:
    # seconds, checking every poll: seconds (default 10, matching
    # Ansible) until it finishes or the async: timeout elapses; poll: 0
    # returns immediately with the job id instead of waiting at all.
    # Local connections only - see TaskExecutor#execute_async.
    property async_seconds : Int32?
    property poll_seconds : Int32?
    # The parser only sees the task's raw YAML, so a templated value
    # ("{{ n }}") cannot be turned into seconds here - ansible resolves
    # these per host at execution time. Keeping the raw text lets the
    # executor do that resolution instead of silently dropping async
    # behavior for every templated value.
    property async_raw : String?
    property poll_raw : String?
    # block: / rescue: / always: - only set when module_name == "_block"
    # (a pseudo-module marking this Task as a block rather than a plugin
    # invocation). Blocks can nest, since these are themselves Task lists.
    property block_tasks : Array(Task)?
    property rescue_tasks : Array(Task)?
    property always_tasks : Array(Task)?
    # Raw names of enclosing block: wrappers (outermost first): Ansible templates
    # them strictly when a child runs and fails that child (issue: ikke_t.podman).
    # A task's own name stays lenient; only the chain is tracked.
    property block_name_chain : Array(String)?
    # Parallel to block_name_chain: each entry is the origin context of the
    # corresponding enclosing block's own `name:` VALUE (first character of
    # the rendered-to-be scalar), nil when no source map located it - the
    # child task's own file section has no `name:` key for the block, so
    # the keyword-failure chain's middle link must be pointed at the
    # block's own line the way ansible-core 2.19 does.
    property block_name_chain_origins : Array(String?)?
    # Which of Ansible's handler BLOCKS this handler was loaded in. The
    # strategy resolves a notification by walking the play's handler
    # blocks in REVERSE (a later block wins over an earlier one) but each
    # block FORWARD, so inside one block the FIRST same-named definition
    # wins, not the last. Each role's handlers/main.yml and the play's own
    # handlers: section are one block apiece (issue #1254).
    property handler_block_id : Int32 = 0
    # Set on every task loaded from a role (tasks/main.yml and
    # handlers/main.yml alike) by RoleLoader. role_defaults is the lowest
    # precedence tier (role's defaults/main.yml); role_vars sits above
    # play/host vars but below the task's own vars: (role's vars/main.yml,
    # merged with the role invocation's own vars:). role_files_dir/
    # role_templates_dir let the executor resolve a copy:/template: src:
    # relative to the role's files//templates/ directory, since the
    # plugin subprocess itself has no concept of roles.
    property role_defaults : Hash(String, JSON::Any)?
    property role_vars : Hash(String, JSON::Any)?
    # Where each of the role layers' raw values was defined - the Origin
    # real prints when a task NAME's template chain fails inside one of
    # them (see VarOrigin). Mirrors role_defaults/role_vars' merges, so a
    # lookup here answers for exactly the value vars_context serves.
    property role_default_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    property role_var_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    # The task's own `vars:` entries' defining positions (the task's own
    # source file) - same Origin purpose as the role layers above.
    property vars_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    property role_files_dir : String?
    property role_templates_dir : String?
    # The role's vars/ directory - where include_vars: and
    # with_first_found: resolve a relative filename from, the same way
    # role_files_dir serves copy:'s src:.
    property role_vars_dir : String?
    # The role's invocation name, exactly as written in `role:`/`name:`
    # (a bare name or a full local path) - exposed to templates as the
    # `ansible_role_name` magic var (dev-sec nginx_hardening's own
    # hardening.conf.j2: `# Generated by Ansible role {{ ansible_role_
    # name }}`). Ansible sets this to the same string the play
    # actually invoked the role with, not a normalized basename -
    # verified against a ansible-playbook run using a full local
    # path for `role:`, which echoed that exact path back.
    property role_name : String?
    # The role's own root directory on disk - exposed to templates as the
    # `role_path` magic var (linux-system-roles/logging's own `include_role:
    # name: "{{ role_path }}/roles/rsyslog"`, a common pattern for a role to
    # reference one of its own private subroles by absolute path).
    property role_path : String?
    # Identity of ONE dynamic include_role: execution (a fresh random
    # token per run_include_role_once - per host, per loop item). What
    # `meta: end_role` keys its per-host "role ended" flag on: two
    # invocations of the same role in one play are independent for
    # end_role purposes (verified against ansible-core 2.19.4 - a looped
    # include_role whose first item ends the role still runs the second
    # item in full). Statically loaded role tasks (roles:/import_role:)
    # leave this nil and key on role_path instead - a static role body
    # executes exactly once per play, so the path is already a unique
    # invocation identity there.
    property role_invocation_id : String?
    # Run-time dedup identity of the meta/main.yml dependency load (issue #320):
    # an identical re-invocation skips only if an earlier one completed a
    # non-skipped task for that host. nil outside meta dependencies / allow_duplicates.
    property role_dedup_key : String? = nil
    property role_occurrence_id : Int64? = nil
    # Whether THIS occurrence's own allow_duplicates: was written
    # false - the executor's skip gate checks the OCCURRENCE's flag
    # (real reads it off the task's own role object) while the tally
    # itself credits any occurrence's run.
    property? role_dedup_gated : Bool = false
    # The chain of ancestor role names (root-first, NOT including this
    # role's own name) that led to this role being invoked via
    # include_role: from within another role's own tasks - exposed as
    # the `ansible_parent_role_names` magic var. Empty/nil for a role
    # listed directly under a play's own `roles:` (not nested inside any
    # other role). Several real collections (prometheus.prometheus's own
    # `_common` shared-logic role, invoked by every exporter role) guard
    # against direct invocation with `ansible_parent_role_names is
    # defined and ansible_parent_role_names | length > 0`.
    property role_parent_names : Array(String)?
    # Ancestors' role_path roots, same rules as role_parent_names: Ansible searches
    # the whole parent-role chain for template:/copy: src: (prometheus exporter).
    property role_parent_paths : Array(String)?
    # The `namespace.collection` this task's own role belongs to -
    # exposed as the `ansible_collection_name` magic var, only ever set
    # for a role invoked via its full `namespace.collection.role` FQCN
    # (a collection-shipped role, as opposed to a plain Galaxy role
    # install). Several real collections use it to strip their own
    # namespace prefix back off `ansible_parent_role_names` (prometheus.
    # prometheus._common's own `regex_replace(ansible_collection_name ~
    # '.', '')`, computing a short service/tag name from the invoking
    # role's FQCN).
    property ansible_collection_name : String?
    # include_tasks: - only set when module_name == "_include_tasks".
    # Unlike import_tasks (resolved at parse time), the file path may be
    # templated ({{ vars }}) and isn't resolved until this task actually
    # runs, so both the raw path and the directory to resolve it against
    # (wherever the include_tasks: line itself lives) are carried on the
    # Task for the executor to use at run time.
    property include_file : String?
    # The same value as include_file when the playbook wrote it as a
    # non-string YAML literal (`file: 21`), kept native: Ansible's
    # fatal include dump echoes the value as written - `"include": 21`,
    # not `"include": "21"` - while the path it is resolved from is the
    # Python str() of it. nil for every ordinary (string) path.
    property include_file_native : JSON::Any?
    property include_file_dir : String?
    # The include_tasks: path VALUE's own source position (line, column),
    # from the parse-time source map. ansible tags each YAML value with
    # its defining position, so a top-level fact read reached from the
    # path prints the INJECT_FACTS_AS_VARS deprecation Origin'd at that
    # value - the free-form scalar, or the mapping form's `file:` value
    # (live-verified vs 2.21.6, shifteoops.apache_role's
    # `include_tasks: "setup-{{ ansible_os_family }}.yml"`, issue #1093).
    property include_file_origin : {Int32, Int32}?
    # meta: - only set when module_name == "_meta". Holds the meta action
    # ("clear_facts"); see TaskExecutor#execute_meta.
    property meta_action : String?

    # include_vars: - only set when module_name == "_include_vars".
    # include_vars_file is the file to load (may be templated, so it is
    # resolved at run time); include_vars_name is the optional `name:`
    # parameter, which loads the file into a single dict variable of that
    # name instead of merging its keys into the context.
    def include_vars_file : String?
      include_vars_kw.file
    end

    def include_vars_file=(value : String?)
      include_vars_kw.file = value
    end

    def include_vars_name : String?
      include_vars_kw.name
    end

    def include_vars_name=(value : String?)
      include_vars_kw.name = value
    end

    # The raw `hash_behaviour:` value (templated, so resolved at run time) -
    # `merge` combines the freshly loaded dict with what the variables
    # already held, anything else (including `replace`) overwrites. See
    # TaskExecutor#include_vars_apply_hash_behaviour.
    def include_vars_hash_behaviour : String?
      include_vars_kw.hash_behaviour
    end

    def include_vars_hash_behaviour=(value : String?)
      include_vars_kw.hash_behaviour = value
    end

    # The task-argument key ansible-core pins its Origin on for a top-level
    # fact read inside include_vars's own path: the free-form statement's
    # `include_vars:` key, `file:` in the mapping form, `dir:` for dir mode
    # (live-verified against 2.21.6 - each names that value's own column).
    # The path is templated by the executor rather than the generic task-arg
    # finalization, so the key has to be kept from parse time.
    def include_vars_origin_key : String?
      include_vars_kw.origin_key
    end

    def include_vars_origin_key=(value : String?)
      include_vars_kw.origin_key = value
    end

    # dir:-mode parameters (Ansible's include_vars directory form,
    # the Ansible module) - include_vars_dir is
    # the (possibly templated) directory to load every vars file from;
    # include_vars_depth is the raw `depth:` string (templated, resolved
    # at run time - Ansible's depth: 0 default means UNLIMITED
    # recursion, depth: 1 means top-level files only); files_matching/
    # ignore_files/extensions/ignore_unknown_extensions mirror the
    # module's own options. The executor's execute_include_vars_dir
    # owns the details.
    def include_vars_dir : String?
      include_vars_kw.dir
    end

    def include_vars_dir=(value : String?)
      include_vars_kw.dir = value
    end

    def include_vars_depth : String?
      include_vars_kw.depth
    end

    def include_vars_depth=(value : String?)
      include_vars_kw.depth = value
    end

    def include_vars_files_matching : String?
      include_vars_kw.files_matching
    end

    def include_vars_files_matching=(value : String?)
      include_vars_kw.files_matching = value
    end

    def include_vars_ignore_files : Array(String)?
      include_vars_kw.ignore_files
    end

    def include_vars_ignore_files=(value : Array(String)?)
      include_vars_kw.ignore_files = value
    end

    def include_vars_ignore_unknown_extensions : Bool?
      include_vars_kw.ignore_unknown_extensions
    end

    def include_vars_ignore_unknown_extensions=(value : Bool?)
      include_vars_kw.ignore_unknown_extensions = value
    end

    def include_vars_extensions : Array(String)?
      include_vars_kw.extensions
    end

    def include_vars_extensions=(value : Array(String)?)
      include_vars_kw.extensions = value
    end

    # 2.20 made a non-list `extensions:` an error ("The 'extensions'
    # option must be a list."); a bare string used to be wrapped into a
    # one-element list silently.
    def include_vars_extensions_type_error? : Bool
      include_vars_kw.extensions_type_error?
    end

    def include_vars_extensions_type_error=(value : Bool)
      include_vars_kw.extensions_type_error = value
    end

    # 2.20 deprecated a bare-string `ignore_files:` (still accepted, one
    # deprecation warning per run) - removed in 2.24.
    def include_vars_ignore_files_string_deprecated? : Bool
      include_vars_kw.ignore_files_string_deprecated?
    end

    def include_vars_ignore_files_string_deprecated=(value : Bool)
      include_vars_kw.ignore_files_string_deprecated = value
    end

    # The first include_vars: argument Ansible's action-level validation
    # loop rejects ("<key> is not a valid option in include_vars"), and
    # whether a file:-style key appears beside a dir:-style key (the
    # "You are mixing file only and dir only arguments" failure). Both
    # fire at RUN time in Ansible, never at parse - see
    # execute_include_vars.
    def include_vars_invalid_arg : String?
      include_vars_kw.invalid_arg
    end

    def include_vars_invalid_arg=(value : String?)
      include_vars_kw.invalid_arg = value
    end

    def include_vars_mixed? : Bool
      include_vars_kw.mixed?
    end

    def include_vars_mixed=(value : Bool)
      include_vars_kw.mixed = value
    end

    # Python type name of a truthy non-string include_vars file:/dir: value: the
    # plugin crashes with it before any str() copy (live-verified vs 2.21.6);
    # falsy non-strings are discarded ({nil} needle). nil for string values.
    def include_vars_file_type_error : String?
      include_vars_kw.file_type_error
    end

    def include_vars_file_type_error=(value : String?)
      include_vars_kw.file_type_error = value
    end

    def include_vars_dir_type_error : String?
      include_vars_kw.dir_type_error
    end

    def include_vars_dir_type_error=(value : String?)
      include_vars_kw.dir_type_error = value
    end

    # vars: on an include_tasks: statement - visible to every task in the
    # included file (unlike import_tasks:'s vars:, which is merged
    # directly into each imported task at parse time, this has to be
    # carried on the Task and propagated at execution time, same as loop:'s
    # item).
    property statement_vars : Hash(String, JSON::Any)?
    # The include-params precedence tier: every dynamic include_tasks:'s
    # `vars:`, merged down the chain of dynamic includes that loaded this
    # task (outermost first, so the innermost include wins). ansible-core
    # merges Task#get_include_params() AFTER the task-vars tier and after
    # include_vars/set_fact (vars/manager.py), so an include's vars: outrank
    # both the included task's own `vars:` and a set_fact of the same name.
    # A loading statement's own vars: join this tier for the statement
    # itself (Task#get_include_params merges self.vars for includes);
    # build_vars_context adds include_vars on top for that case.
    property include_params : Hash(String, JSON::Any)?
    # apply: on include_tasks:/include_role: - Ansible builds an implicit parent
    # BLOCK, so loaded tasks inherit these as block defaults (task's own wins);
    # the executor merges them post-load, tags: included. Templated become:/
    # check_mode: take their parse-time value (as parse_block_task).
    property include_apply_become : Bool?
    # The apply mapping's become: is post-validated on every task the
    # include loads (real never validates it on the include statement
    # itself), so an unconvertible value fails the loaded tasks - and its
    # value token labels their chain (issue #1497).
    property? include_apply_become_written : Bool = false
    property include_apply_become_invalid : String? = nil
    property include_apply_become_origin : {String, Int32, Int32}? = nil
    property include_apply_become_user : String?
    property include_apply_become_flags : String?
    property include_apply_become_method : String?
    property include_apply_check_mode : Bool?
    property include_apply_check_mode_expr : String?
    property include_apply_vars : Hash(String, JSON::Any)?
    property include_apply_when : String?
    property include_apply_when_list : Array(String)?
    # `apply: {tags: [...]}` on an include_tasks:/include_role: - unlike
    # the statement's own tags:, these ARE given to every task the include
    # loads (Ansible's implicit apply-Block carries them), so the
    # executor's runtime tag filter merges them into the inherited
    # context (live-verified vs 2.19.11: apply tags change
    # --tags/--skip-tags/never selection of the loaded tasks exactly like
    # an enclosing block's tags would). nil when no apply: was given.
    property include_apply_tags : Array(String)?
    # The apply mapping's tags VALUE token - real builds the include's
    # implicit apply-Block only when the include actually runs, so its
    # reserved-tagnames warning (if any) prints then, not at load.
    property include_apply_tags_origin : {String, Int32, Int32}? = nil

    # include_role: - only set when module_name == "_include_role". The
    # dynamic counterpart to a roles: list entry: resolved at execution
    # time (role name may be templated), via RoleLoader, same as roles:.
    def include_role_name : String?
      include_role_kw.name
    end

    def include_role_name=(value : String?)
      include_role_kw.name = value
    end

    def include_role_vars : Hash(String, JSON::Any)?
      include_role_kw.vars
    end

    def include_role_vars=(value : Hash(String, JSON::Any)?)
      include_role_kw.vars = value
    end

    def include_role_dir : String?
      include_role_kw.dir
    end

    def include_role_dir=(value : String?)
      include_role_kw.dir = value
    end

    # tasks_from: - loads tasks/<name>.yml instead of tasks/main.yml.
    # Common in collection-shipped "shared logic" roles (e.g.
    # prometheus.prometheus's own _common role, invoked repeatedly by
    # every exporter role with a different tasks_from: per call - one
    # role directory, several distinct task-file entry points).
    def include_role_tasks_from : String?
      include_role_kw.tasks_from
    end

    def include_role_tasks_from=(value : String?)
      include_role_kw.tasks_from = value
    end

    # vars_from: - loads vars/<name>.yml instead of vars/main.yml as the
    # role's own vars. Issue #128 found krikri parsed (and validated) the
    # key but discarded it, so a role gated on a var defined only in the
    # alt vars file failed its `when:` as undefined while Ansible passed.
    def include_role_vars_from : String?
      include_role_kw.vars_from
    end

    def include_role_vars_from=(value : String?)
      include_role_kw.vars_from = value
    end

    # defaults_from: - loads defaults/<name> instead of defaults/main.yml
    # (real's Role._load_role_yaml('defaults', main=from_files['defaults'])),
    # so the role's defaults/main.yml is not read at all. handlers_from:
    # does the same for handlers/. Issue #2566: both keys were parsed and
    # validated but never applied, so a role invoked that way ran with the
    # wrong defaults - or failed on a handler only handlers/<name> defines.
    def include_role_defaults_from : String?
      include_role_kw.defaults_from
    end

    def include_role_defaults_from=(value : String?)
      include_role_kw.defaults_from = value
    end

    def include_role_handlers_from : String?
      include_role_kw.handlers_from
    end

    def include_role_handlers_from=(value : String?)
      include_role_kw.handlers_from = value
    end

    # The enclosing play's `collections:` at parse time - the runtime
    # include_role search-path display carries that prefix (live-verified
    # vs 2.19.11), but the executor only has the task, not the play.
    def include_role_collections : Array(String)?
      include_role_kw.collections
    end

    def include_role_collections=(value : Array(String)?)
      include_role_kw.collections = value
    end

    # The play's AnsibleCollectionConfig.default_collection at parse time,
    # for the same reason: a runtime include_role:/import_role: resolves a
    # bare name inside that collection (real's IncludeRole passes its own
    # collections list, which _ensure_default_collection heads with it).
    def include_role_default_collection : String?
      include_role_kw.default_collection
    end

    def include_role_default_collection=(value : String?)
      include_role_kw.default_collection = value
    end

    # The `name:` (or `role:`) value's own line/column inside the task's
    # source - the runtime role-not-found failure's Origin block points
    # there, not at the task's first key (live-verified vs 2.19.11).
    def include_role_name_origin : {Int32, Int32}?
      include_role_kw.name_origin
    end

    def include_role_name_origin=(value : {Int32, Int32}?)
      include_role_kw.name_origin = value
    end

    # For an include_role: whose `loop:` is a literal YAML sequence, each
    # entry's own line/column. Real's looped role-not-found Origin points
    # at the failing ITEM's position, not the name: value (live-verified
    # vs 2.19.11). nil when the loop is not a literal sequence.
    def include_role_loop_item_origins : Array({Int32, Int32})?
      include_role_kw.loop_item_origins
    end

    def include_role_loop_item_origins=(value : Array({Int32, Int32})?)
      include_role_kw.loop_item_origins = value
    end

    # --list-tasks/--list-tags display (TaskLister): the include-family
    # directive key AS WRITTEN (`include_role:`,
    # `ansible.builtin.include_tasks:`, ...). Real's listtasks CLI prints
    # the bare action for a task with no `name:` of its own - for the
    # include statements that is this key, not the synthesized
    # "<action> : <role>" display name Task#name carries for runtime
    # banners. nil for plain module tasks, whose AS-WRITTEN action is
    # already what Task#name holds when unnamed.
    property written_action : String?
    # Whether the task had its own `name:` key in the YAML. Real's
    # --list-tasks prints `task.action` (no role prefix) when task.name
    # is unset and `task.get_name()` ("role : name") otherwise; krikri
    # names unnamed tasks with their as-written action, so without this
    # flag the two are indistinguishable and an unnamed task inside a
    # role wrongly gained the "role : " prefix in the listing.
    property? has_explicit_name : Bool = false

    # An include_role:'s own boolean keyword (public/allow_duplicates/
    # rolespec_validate) whose value real cannot convert to a Python bool
    # - Ansible reports that before it resolves the role at all, as a normal
    # task failure (see RoleBoolKeywords). nil for every convertible (or
    # templated) value, and always nil for a static import_role:, where
    # the same failure is a playbook-load abort instead.
    def include_role_bool_failure : RoleBoolKeywords::Failure?
      include_role_kw.bool_failure
    end

    def include_role_bool_failure=(value : RoleBoolKeywords::Failure?)
      include_role_kw.bool_failure = value
    end

    # A DYNAMIC include_role: whose name/role: value is present but NOT a
    # string - real's IncludeRole.load only requires the KEY to exist, the
    # type check happens later in RoleInclude.load ("Invalid role
    # definition."), which for the dynamic form runs at RUN time, after the
    # task banner has printed (issue #761). Holds the raw value (as JSON)
    # so the executor can abort the run the way real's escaped exception
    # does; a static import_role:'s same value refuses the whole playbook
    # at parse time instead (see parse_include_role) and never reaches the
    # executor.
    def include_role_nonstring_name : JSON::Any?
      include_role_kw.nonstring_name
    end

    def include_role_nonstring_name=(value : JSON::Any?)
      include_role_kw.nonstring_name = value
    end

    # The include_role: directive's own args AS WRITTEN (name/tasks_from/
    # vars_from/apply/allow_duplicates/...), unrendered. Ansible's IncludeRole
    # result carries them back out under `include_args` - but RENDERED, per
    # invocation (live-verified vs 2.19.11: `name: "{{ rn }}"` registers
    # include_args.name as the resolved role name) - so the executor renders
    # each value when it builds the registered result (issue #888).
    def include_role_args : Hash(String, JSON::Any)?
      include_role_kw.args
    end

    def include_role_args=(value : Hash(String, JSON::Any)?)
      include_role_kw.args = value
    end

    # public:/allow_duplicates: as CONVERTED to bool at parse time (the
    # executor needs the converted value, not the raw YAML - `public:
    # "false"` and `public: 0` are private in real, which converts
    # through its bool table before deciding). nil when unwritten (the
    # role default then applies); a TEMPLATED value keeps its raw string
    # in the corresponding property below and is converted per host.
    def include_role_public : Bool?
      include_role_kw.public
    end

    def include_role_public=(value : Bool?)
      include_role_kw.public = value
    end

    def include_role_public_tmpl : String?
      include_role_kw.public_tmpl
    end

    def include_role_public_tmpl=(value : String?)
      include_role_kw.public_tmpl = value
    end

    def include_role_allow_duplicates : Bool?
      include_role_kw.allow_duplicates
    end

    def include_role_allow_duplicates=(value : Bool?)
      include_role_kw.allow_duplicates = value
    end

    def include_role_allow_duplicates_tmpl : String?
      include_role_kw.allow_duplicates_tmpl
    end

    def include_role_allow_duplicates_tmpl=(value : String?)
      include_role_kw.allow_duplicates_tmpl = value
    end

    # A STATIC import_role:'s own vars:/when: recorded at parse time for
    # the enclosing-block propagation in execute_block_multi (the block
    # splices the import's tasks in at run time, so the enclosing vars
    # must reach them then - see RoleLoader's static-splice notes).
    property static_import_block_vars : Hash(String, JSON::Any)?
    property static_import_block_var_origins : Hash(String, VarOrigin)?
    # A dict-form name/role:'s inner mapping split: non-role/name/tags/
    # when keys are role PARAMS (they reach the role's vars over its
    # own vars/main.yml but under the statement's vars:), tags:/when:
    # inherit like a roles: entry's.
    property dict_role_params : Hash(String, JSON::Any)?
    property dict_role_tags : Array(String)?
    property dict_role_when : String?

    # Synthesized by RoleLoader when a role ships argument specs
    # (meta/argument_specs.yml/.yaml/.json, or the meta main file's
    # argument_specs: key) -
    # only set when module_name == "_validate_argument_spec". Ansible
    # auto-inserts this as the role's first task ("Validating arguments
    # against arg spec 'main' - <short_description>"); holds the entry
    # point's `options:` map (name -> {type, required, ...}) for
    # TaskExecutor#execute_validate_argument_spec to check the effective
    # vars against.
    def validate_argument_spec_options : Hash(String, JSON::Any)?
      validate_argument_spec_kw.c_options
    end

    def validate_argument_spec_options=(value : Hash(String, JSON::Any)?)
      validate_argument_spec_kw.c_options = value
    end

    # True only on the role-synthesized validate_argument_spec task. Real
    # never templates that task's banner name: its `name` is built in
    # Python (Role._create_validation_task), not read from YAML, so under
    # 2.19's template-trust model it is never trusted as a template -
    # a short_description containing `{{ role_name }}` (trallnag.endlessh,
    # issue #856) or even the always-defined `{{ inventory_hostname }}`
    # banners RAW, with no `<< error >>` marker rewriting or warning. A
    # user-written validate_argument_spec task's `name:` comes from YAML
    # and templates normally, so this must only ride the synthesized one.
    def validate_argument_spec_auto_name? : Bool
      validate_argument_spec_kw.c_auto_name?
    end

    def validate_argument_spec_auto_name=(value : Bool)
      validate_argument_spec_kw.c_auto_name = value
    end

    # True for a USER-written `validate_argument_spec:` task (any spelling),
    # false for the role-synthesized one. The inline form validates against
    # the task's vars context COMBINED with its own `provided_arguments:`
    # (ansible-core's action plugin always validates
    # combine_vars(args_from_task_vars, provided_arguments) - verified in
    # the 2.19.11 plugin source and live: a play var satisfies an inline
    # required option), and its validate_args_context is {} (the role
    # machinery is what injects the role context into the synthesized
    # task's args), while its [ERROR] block pins Origin at the task's own
    # source location instead of <unknown>.
    def validate_argument_spec_inline? : Bool
      validate_argument_spec_kw.c_inline?
    end

    def validate_argument_spec_inline=(value : Bool)
      validate_argument_spec_kw.c_inline = value
    end

    # Inline-only: an `argument_spec:` written as a Jinja STRING (the
    # real-world form
    # `"{{ (lookup('ansible.builtin.file', role_path ~ '/meta/argument_specs.yml') | from_yaml).argument_specs.main.options }}"`)
    # is resolved at EXECUTION time with the task's vars context - a
    # literal dict is pre-parsed into validate_argument_spec_options
    # instead and this stays nil.
    def validate_argument_spec_raw_options : String?
      validate_argument_spec_kw.c_raw_options
    end

    def validate_argument_spec_raw_options=(value : String?)
      validate_argument_spec_kw.c_raw_options = value
    end

    # Inline-only: the Python class name Ansible's datatag layer reports
    # for an `argument_spec:` that is neither a mapping nor a string.
    # Captured at parse time because the executor cannot recover it: a
    # literal dict is pre-parsed into validate_argument_spec_options and
    # both an explicit YAML null and an absent key read as nil there, and
    # the name follows the VALUE's type, not its content - real 2.19.11
    # fails the task with the value's own class (live-verified: bools ride
    # untagged `<class 'bool'>`, an explicit null is `<class 'NoneType'>`,
    # ints/lists the _AnsibleTagged* subclasses, floats the same rule)
    # BEFORE any option validation runs.
    def validate_argument_spec_non_dict_type : String?
      validate_argument_spec_kw.c_non_dict_type
    end

    def validate_argument_spec_non_dict_type=(value : String?)
      validate_argument_spec_kw.c_non_dict_type = value
    end

    # Inline-only: the task's own `provided_arguments:` dict (literal
    # form). These override same-named vars in the vars context
    # (combine_vars order) and are templated at execution time.
    def validate_argument_spec_provided : Hash(String, JSON::Any)?
      validate_argument_spec_kw.c_provided
    end

    def validate_argument_spec_provided=(value : Hash(String, JSON::Any)?)
      validate_argument_spec_kw.c_provided = value
    end

    # Inline-only: a `provided_arguments:` written as a JINJA STRING,
    # kept raw for execution-time resolution (a template resolving to a
    # mapping validates normally; any other resolved type fails the
    # action plugin's dict check).
    def validate_argument_spec_raw_provided : String?
      validate_argument_spec_kw.c_raw_provided
    end

    def validate_argument_spec_raw_provided=(value : String?)
      validate_argument_spec_kw.c_raw_provided = value
    end

    # Inline-only: the Python class name for a literal non-mapping
    # `provided_arguments:` (int/list/null/...). Real's action plugin
    # checks its type right after argument_spec's, before any option
    # validation (live-verified vs 2.19.11: an explicit null is
    # `<class 'NoneType'>`, ints/lists the _AnsibleTagged* subclasses).
    def validate_argument_spec_non_dict_provided_type : String?
      validate_argument_spec_kw.c_non_dict_provided_type
    end

    def validate_argument_spec_non_dict_provided_type=(value : String?)
      validate_argument_spec_kw.c_non_dict_provided_type = value
    end

    # Inline-only: the task's own action args (task keywords excluded, in
    # YAML order) when the task has NO `argument_spec:` key at all. Real's
    # action plugin raises '"argument_spec" arg is required in args: <dict
    # repr>' for that shape; the executor reproduces the repr from here.
    def validate_argument_spec_missing_args : Hash(String, JSON::Any)?
      validate_argument_spec_kw.c_missing_args
    end

    def validate_argument_spec_missing_args=(value : Hash(String, JSON::Any)?)
      validate_argument_spec_kw.c_missing_args = value
    end

    # The play-level validate_argspec: keyword's implicit task, set on the
    # synthetic task the parser inserts at the front of the play's tasks.
    def validate_argument_spec_context : Hash(String, JSON::Any)?
      validate_argument_spec_kw.c_context
    end

    def validate_argument_spec_context=(value : Hash(String, JSON::Any)?)
      validate_argument_spec_kw.c_context = value
    end

    def validate_argument_spec_spec_file : String?
      validate_argument_spec_kw.c_spec_file
    end

    def validate_argument_spec_spec_file=(value : String?)
      validate_argument_spec_kw.c_spec_file = value
    end

    # True only for the task PlayIterator synthesizes from a play's
    # validate_argspec: keyword: its banner is built in Python (so never
    # templated), its error repr carries a leading name key, and
    # --list-tasks/--list-tags never list it (real lists Play.tasks, before
    # the iterator builds the setup block).
    def validate_argument_spec_play? : Bool
      validate_argument_spec_kw.c_play?
    end

    def validate_argument_spec_play=(value : Bool)
      validate_argument_spec_kw.c_play = value
    end

    def initialize(@name : String, @module_name : String)
      @params = Hash(String, String).new
      @vars = Hash(String, JSON::Any).new
      @tags = [] of String
      @inherited_tags = [] of String
      @retries = 3
      @delay = 5.0
      @delegate_facts = false
      @run_once = false
      @any_errors_fatal = false
    end

    def block? : Bool
      @module_name == BLOCK_MODULE
    end

    def include_tasks? : Bool
      @module_name == INCLUDE_TASKS_MODULE
    end

    def include_role? : Bool
      @module_name == INCLUDE_ROLE_MODULE
    end

    # True when this task came from static import_role: (no banner/recap of its
    # own in real - a parse-time splice) vs dynamic include_role:; suppresses
    # the wrapper's display/counting while its tasks run normally.
    property? is_static_import : Bool = false

    def meta? : Bool
      @module_name == META_MODULE
    end

    def include_vars? : Bool
      @module_name == INCLUDE_VARS_MODULE
    end

    def validate_argument_spec? : Bool
      @module_name == VALIDATE_ARGUMENT_SPEC_MODULE
    end

    def to_s(io : IO) : Nil
      io << "Task(#{@name}, #{@module_name})"
    end
  end

  # The strategies this engine implements. host_pinned is accepted and
  # behaves as free: its only difference is worker affinity, which this
  # engine has no equivalent of. `debug` is Ansible's interactive
  # debugger strategy - linear plus a stdin prompt when a task fails -
  # so it runs as linear here; a play whose tasks all succeed prints the
  # same output either way (live-verified vs ansible-core 2.21.6, issue
  # #1439). Anything else is a third-party strategy plugin, resolved by
  # PlaybookParser.strategy_plugin_source and refused at startup unless
  # the operator opted into the linear retry fallback (issue #1657).
  VALID_STRATEGIES = ["linear", "free", "host_pinned", "debug"]

  # One written `no_log:` as the things below it inherit it. ansible-core
  # resolves the keyword up the parent chain (task, block, import line,
  # `roles:` entry, play), so every level that writes one becomes the
  # value for everything under it that writes none (issue #2970).
  class NoLogScope
    getter? value : Bool
    getter expr : String?
    getter? raw_truthy : Bool
    getter invalid : String?
    getter origin : {String, Int32, Int32}?

    def initialize(@value : Bool, @expr : String?, @raw_truthy : Bool, @invalid : String?, @origin : {String, Int32, Int32}?)
    end

    def apply(task : Task) : Nil
      task.no_log = value?
      task.no_log_expr = expr
      task.no_log_raw_truthy = raw_truthy?
      task.no_log_invalid = invalid
      return unless written_at = origin
      task.record_keyword_origin("no_log", written_at)
    end
  end

  class Play
    # The `no_log:` the CURRENT parse window's parents provide: the play's
    # own, narrowed while a block, import line or `roles:` entry's tasks
    # are parsed.
    property no_log_scope : NoLogScope? = nil
    property name : String
    property hosts : String | Array(String)
    property tasks : Array(Task)
    # Play-level source position (start of the play's own YAML mapping) -
    # Ansible labels the implicit Gathering Facts task's `task path:`
    # line with the play's location, not a task's own.
    property source_file : String? = nil
    property source_line : Int32 = 0
    property source_col : Int32 = 0
    property vars : Hash(String, JSON::Any)
    property? become : Bool = false
    # Raw `{{ ... }}` text when the CURRENT parse window's ambient become:
    # is a templated expression - the play's own, or a block:/import
    # statement's. A task that wrote no become: of its own inherits the
    # expression and renders it per host at execution time (Task
    # #become_expr), the way ansible's inherited FieldAttribute chain hands
    # the block's value down (issue #1845).
    property become_expr : String?
    property become_user : String?
    # Value-token positions of the play's become_user/become_flags/
    # become_method, for the implicit Gathering Facts task's keyword
    # errors: that task has no source position of its own.
    property become_keyword_origins = Hash(String, {String, Int32, Int32}).new

    property become_flags : String?
    property become_method : String?
    # Raw text of a become: value ansible's boolean() refuses, for the
    # CURRENT parse window's ambient default: the play's own become:, or a
    # block:/import_tasks: line's. A task that did not write its own
    # become: copies it (Task#become_invalid) and fails when it runs
    # (issue #1497).
    property become_invalid : String? = nil
    # Source positions of the become-family keyword values the CURRENT
    # parse window carries as ambient defaults, keyed by keyword name. Only
    # an import_tasks: line sets it (inside the same save/set/restore
    # window that makes its become-family keywords the default for the
    # tasks it inlines); a task that takes a keyword's value from this
    # layer copies the entry onto itself (Task#inherited_keyword_origins) so
    # a keyword-templating failure points its chain at the line that
    # actually wrote the value.
    property inherited_keyword_origins : Hash(String, {String, Int32, Int32})? = nil

    # See Task#record_keyword_origin.
    def record_keyword_origin(keyword : String, origin : {String, Int32, Int32}) : Nil
      origins = (@inherited_keyword_origins ||= Hash(String, {String, Int32, Int32}).new)
      origins[keyword] = origin
    end

    # The value-checked keywords written by the play, or by the block/
    # import_tasks: line whose children are being parsed: real validates an
    # inherited value on each task that reaches it, never on the writer.
    property invalid_keywords : Hash(String, InheritedKeyword) = Hash(String, InheritedKeyword).new
    property? gather_facts : Bool
    # Whether the play actually wrote a `gather_facts:` key, as opposed to
    # defaulting to true. Only --gathering explicit needs the distinction:
    # under it, facts are gathered solely for plays that asked in so many
    # words, so "unset" and "explicitly true" cannot be conflated.
    property? gather_facts_set : Bool = false
    # The play's first unconvertible always-post-validated keyword, if it
    # wrote one: real post-validates `gather_facts:`/`force_handlers:`/
    # `max_fail_percentage:` when the play starts and aborts the run (rc=4)
    # before its banner, so the executor reports this instead of running
    # the play.
    property keyword_failure : PlayKeywords::Failure? = nil
    # A play-level validate_argspec: whose Play.post_validate resolution
    # failed (bad type, no play name for `true`, missing meta file, or a
    # meta file without that argument spec): real aborts the whole run
    # (rc=4) when the play is reached, after earlier plays already ran.
    property validate_argspec_failure : ErrorBlock::Node? = nil
    property tags : Array(String)
    property handlers : Array(Task)
    # `force_handlers: true` play keyword - run notified handlers even
    # when a task failed on the host, exactly like the --force-handlers
    # CLI flag (Ansible honors both).
    property? force_handlers : Bool = false
    # `check_mode:` at play scope - simulates every task in the play
    # (Ansible's play-level check_mode, 2.7+). A task's or block's
    # own check_mode: wins over it; nil means unset, inherit the --check
    # CLI flag. check_mode_expr is the raw text when the play-level value
    # is a templated expression, resolved per task at runtime (same
    # shape as Task#check_mode_expr).
    property? check_mode : Bool?
    property check_mode_expr : String?
    # `diff:` at play scope - ansible's Base declares diff as an inherited
    # FieldAttribute alongside check_mode, so a play-level diff: true seeds
    # every task that writes none of its own (live-verified vs 2.21.6,
    # issue #3292). diff_mode_expr carries a templated play-level value for
    # runtime resolution, same as check_mode_expr.
    property? diff_mode : Bool?
    property diff_mode_expr : String?
    # `serial:` - raw batch tokens, each either a count ("2") or a
    # percentage ("50%"). Empty means the play runs against every host at
    # once, which is what this engine always did.
    property serial : Array(String) = [] of String
    # `vars_files:` - each entry is the list of candidate paths for one
    # slot: a plain entry is a one-element list, a nested list is
    # "first of these that exists". Paths may be templated, including
    # against facts, so they are resolved per host at run time.
    property vars_files : Array(Array(String)) = [] of Array(String)
    # Play-level `collections:` keyword - the collections a bare module
    # name in this play's tasks resolves through (task-level `collections:`
    # overrides). Consulted by the controller collection-set awareness
    # check when deciding whether real could resolve a task's module at
    # all; empty when the play writes none (real's default search).
    property collections : Array(String) = [] of String
    # The ENTRY playbook's directory, whose `collections/ansible_collections`
    # tree real's loader searches as play-adjacent INPUT. A play loaded from a
    # collection playbook resolves its bare module names against that
    # collection first (issue #2816), and a collection's own module FILE lives
    # below this root even when the task's file sits deeper inside the tree (a
    # collection playbook's own dir has no `collections/`). nil for a play
    # parsed from a string (unit tests), where only the baked collection data
    # is consulted.
    property collection_root_dir : String? = nil
    # The AnsibleCollectionConfig.default_collection value this play was
    # loaded under. A task that writes its own `collections:` keyword gets it
    # prepended too (task.py's preprocess_data does the same insert before
    # resolution), so it is kept apart from the play's list.
    property default_collection : String? = nil
    # The `collections:` of the role whose tasks are being parsed (its
    # meta/main.yml); set only for the duration of that parse. Ansible gives a
    # role's tasks the role's own list INSTEAD of the play's, which shows in a
    # role-not-found search-path prefix - so a role that declares none is
    # marked with an empty list, and nil means "not inside a role".
    property role_meta_collections : Array(String)? = nil

    # The entry task files whose roles are currently being pre-loaded for
    # STATIC import_role: removed-action refusal
    # (RoleLoader.preload_static_import_role) - the chain in flight, so a
    # role that statically imports itself cannot recurse forever (and a
    # tasks_from: naming a different file is not mistaken for a cycle).
    # Kept on the Play rather than a class-level set: two parses (including
    # the minitest suite's concurrent test fibers) never share a Play
    # object, while every nested static import in one parse does.
    property static_preload_chain : Set(String) = Set(String).new

    # The role dirs a STATIC import_role: named, in the order Ansible's
    # compiler appends them to the play's own role list (a role's
    # meta/main.yml dependencies before the role itself, imports in
    # textual order) - see RoleLoader.enqueue_static_import_scope and
    # #flush_static_role_scope. Held back until the whole play is parsed
    # because Ansible appends the `roles:` entries FIRST, even one
    # written after a pre_tasks: import_role: (live-verified vs 2.21.6:
    # `roles: [y]` plus a pre_tasks import of `x`, both defining `col`,
    # resolves outside any role to x's value), while this engine parses
    # pre_tasks: before roles:.
    property pending_static_role_scope : Array(String) = [] of String
    # Role dirs whose vars file the static preload already published
    # (its vars_from: file) - the flush must not clobber it with main.yml.
    property static_import_vars_published_dirs : Set(String) = Set(String).new

    # All roles:' defaults+vars merged in role order, two layers either side of
    # play vars:. Real loads ALL roles' vars at play SETUP, so a role sees later
    # roles' vars (live-verified vs 2.19.4; geerlingguy.php php_packages).
    property all_role_defaults : Hash(String, JSON::Any) = Hash(String, JSON::Any).new
    property all_role_vars : Hash(String, JSON::Any) = Hash(String, JSON::Any).new
    # A dynamic include_role: with public: true appends its role (and
    # dependencies) to real's play.roles - its own vars/defaults become
    # play-wide from that point. Executor@{dyn_public_*} mirrors. Only
    # the DYNAMIC path writes here (static imports use the layers above).
    property dyn_public_defaults : Hash(String, JSON::Any) = Hash(String, JSON::Any).new
    property dyn_public_vars : Hash(String, JSON::Any) = Hash(String, JSON::Any).new
    property dyn_public_default_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    property dyn_public_var_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    # Origins for the play-level `vars:` entries and the play-wide role
    # layers (see Task#role_var_origins for what consumes them).
    property var_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    property all_role_default_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    property all_role_var_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new
    # This play's own YAML source map - labels roles:-entry vars and the
    # play's vars: with their defining positions.
    property source_map : YamlSourceMap? = nil
    # `any_errors_fatal:` - one host failing aborts the play for ALL of
    # them. `max_fail_percentage:` - abort once the share of failed hosts
    # is strictly greater than this (both per serial: batch).
    # `module_defaults:` - per-module default arguments, keyed by module
    # name. Applies at play, block and task scope, nearest wins, and an
    # argument the task sets itself always wins over a default.
    property module_defaults : Hash(String, Hash(String, String)) = Hash(String, Hash(String, String)).new
    # `order:` - the order hosts are processed in: inventory (default),
    # reverse_inventory, sorted, reverse_sorted, shuffle.
    property order : String? = nil
    # `strategy:` - linear (default) runs every host through a task
    # before any starts the next; free lets each host run the whole task
    # list independently.
    property strategy : String? = nil
    # A third-party strategy plugin this play named and this engine cannot
    # execute (see PlaybookParser.strategy_plugin_source). Only set when
    # the operator opted into the linear run via StrategyRetryFallback's
    # env setting - otherwise the play is refused at startup (issue
    # #1657). The executor then falls back to StrategyRetryFallback's
    # retry settings for a task that wrote neither `until:` nor
    # `retries:` (issue #1542).
    property? ignored_strategy_plugin : Bool = false
    # The pre-built [ERROR]+Origin block for an unresolvable `strategy:`,
    # refused by krikri-playbook.cr at the play's start (after its PLAY
    # banner, like real) instead of at load (issue #3484).
    property invalid_strategy_render : String? = nil
    # `gather_subset:` - which fact families the implicit fact gathering
    # collects (all, min, network, hardware, mounts, and !negations).
    property gather_subset : Array(String) = [] of String
    # `gather_timeout:` / `fact_path:` - real play keywords feeding the
    # implicit setup call: per-family fact-collection timeout in seconds
    # (real default 10) and the directory *.fact custom facts are
    # gathered into ansible_local from (real default
    # /etc/ansible/facts.d).
    property gather_timeout : Int64? = nil
    property fact_path : String? = nil
    # `remote_user:` at play scope - the connection user, i.e. what
    # `ansible_user` would say. A task's own remote_user: wins over it.
    property remote_user : String? = nil
    # `port:` at play scope - the connection port, not a template
    # variable (`ansible_port` stays undefined, live-verified vs 2.21.6).
    # A block's or task's own port: wins over it (nearest FieldAttribute
    # position). Also the ambient-inheritance carrier parse_block_task
    # swaps for an enclosing block's own value while its children parse.
    property port : Int32? = nil
    property port_expr : String? = nil
    property port_invalid : String? = nil
    property port_origin : {String, Int32, Int32}? = nil
    # `connection:` at play scope - the connection plugin every task in
    # the play defaults to (Ansible's play-level connection keyword; runs
    # the whole play locally on the controller for "local"). Lower
    # precedence than any ansible_connection var an inventory/play var
    # sets, higher than the smart->ssh fallback; a task's own connection:
    # wins over it.
    property connection : String? = nil
    # `debugger:` at play scope - always/never/on_failed/on_skipped/
    # on_unreachable. A task's own debugger: wins.
    property debugger : String? = nil
    # `ignore_unreachable:` at play scope - every task and handler in the
    # play inherits it, because ansible makes it an inherited
    # FieldAttribute (play -> block -> task, issue #1480). Also the
    # ambient-inheritance carrier parse_block_task swaps for an enclosing
    # block's own value while its children parse, so precedence is
    # task > block > play with no parent pointers.
    property? ignore_unreachable : Bool = false
    # `timeout:` at play scope - the play's default per-task wall-clock
    # limit every task inherits (Ansible's play-level `timeout:` keyword;
    # live-verified vs 2.19.11: a play-level timeout: 2 fails each task
    # that runs past it). Also the ambient-inheritance carrier the block
    # parser uses: parse_block_task temporarily raises this to the
    # block's own value while its children parse, so precedence is
    # task > block > play with no parent pointers needed.
    property task_timeout : Int64? = nil
    property task_timeout_expr : String? = nil
    # Python repr of an unconvertible play- or block-level timeout: value.
    # Play.post_validate skips inherited FieldAttributes, so real hands the
    # value down to each task's own post_validate and the first task that
    # runs fails its int conversion (same reasoning as
    # Play#become_invalid; issue #2922).
    property task_timeout_invalid : String? = nil
    # The value token of the play's/block's own `timeout:` - carried to
    # every task that inherits the value, like port_origin.
    property task_timeout_origin : {String, Int32, Int32}? = nil
    # `throttle:` at play scope - the cap every task inherits, and the
    # same ambient-inheritance carrier task_timeout is: parse_block_task
    # swaps in an enclosing block's own value while its children parse, so
    # precedence is task > block > play without parent pointers. Kept in
    # its as-written shape for the same dispatch-time conversion real
    # performs (see ThrottleValue).
    property throttle_value : ThrottleValue = ThrottleValue::ABSENT
    # `environment:` at play scope - the env-var dict every task in the
    # play starts from (Ansible's play-level environment keyword; a
    # task's or block's own value wins per variable). Stored as a
    # one-element layer list so parse_block_task can stack block layers
    # on top with the same ambient-inheritance save/set/restore pattern
    # become/check_mode/timeout use; each task snapshots the list at
    # parse time (Task#inherited_environment).
    property environment_layers : Array(Hash(String, String) | String) = [] of Hash(String, String) | String
    # Source position of each #environment_layers entry, layer for layer -
    # see Task#inherited_environment_origins, which each task snapshots from
    # this list alongside the layers themselves.
    property environment_layer_origins : Array(Hash(String, {String, Int32})) = [] of Hash(String, {String, Int32})
    # `vars_prompt:` - name/prompt/private/default per entry, asked
    # before the play runs.
    property vars_prompt : Array(Hash(String, String)) = [] of Hash(String, String)
    property? any_errors_fatal : Bool = false
    property run_once_expr : String? = nil
    property any_errors_fatal_expr : String? = nil
    property max_fail_percentage : Float64? = nil

    def initialize(@name : String, @hosts : String | Array(String))
      @tasks = [] of Task
      @vars = Hash(String, JSON::Any).new
      @gather_facts = true
      @tags = [] of String
      @handlers = [] of Task
    end

    def to_s(io : IO) : Nil
      io << "Play(#{@name}, hosts: #{@hosts}, #{@tasks.size} tasks)"
    end
  end

  ERROR_PREFIX = "[ERROR]: "

  # Shared base for exceptions whose raise site built a full stderr block:
  # the message is the block's first line without ERROR_PREFIX unless the
  # subclass supplies one explicitly.
  abstract class RenderedError < Exception
    include TypedRefusal
    getter render : String
    getter exit_code : Int32

    def initialize(@render : String, message : String? = nil, *,
                   fallback : String? = nil, @exit_code : Int32 = 4)
      super(message || render.lines.first?.try(&.lchop(ERROR_PREFIX)) || fallback || render)
    end
  end

  # Shared base for exceptions carrying an optional pre-built stderr block.
  # Every subclass carries the exit code its load refusal uses (4, ansible's
  # parser-error code, unless overridden - the rc=1 refusals below), so
  # krikri-playbook.cr needs no per-class rescue arm for them (issue #3479).
  abstract class OptionalRenderError < Exception
    include TypedRefusal
    property render : String?
    getter exit_code : Int32

    def initialize(message : String, @render : String? = nil, *, @exit_code : Int32 = 4)
      super(message)
    end

    # Prints this refusal the way the parse-time ladder's shared arm does:
    # the pre-built block, or a bare [ERROR] line when the raise site had
    # no source position. Subclasses whose no-render shape differs
    # override this (issue #3479).
    def print_refusal : Nil
      if render
        STDERR.print render
      else
        STDERR.puts "[ERROR]: #{message}".colorize(:red)
      end
    end
  end

  # A YAML syntax error in a playbook, carrying enough structure to be
  # rendered the way ansible-playbook renders one (see #render).
  class YamlSyntaxError < Exception
    include TypedRefusal
    getter path : String
    getter line : Int32
    getter column : Int32
    getter detail : String

    # libyaml's own wording for the single most common playbook YAML
    # mistake (an unquoted value containing ": "), kept as the fallback
    # for when ansible's colon heuristic (below) does not fire on the
    # offending line.
    COLON_DETAIL  = "mapping values are not allowed in this context"
    COLON_MESSAGE = "Colons in unquoted values must be followed by a non-space character."
    TAB_DETAIL    = "found a tab character"
    TAB_MESSAGE   = "Tabs are usually invalid in YAML."
    # ansible-core's loader refuses a collection used as a mapping key
    # with its own wording (not libyaml's - libyaml parses `key: {{ x }}`
    # happily as a flow-mapping key); verified against 2.19: rc=4, this
    # exact message, and the same worked-example block the colon error
    # appends, with a template-shaped example instead.
    QUOTING_MESSAGE = "This may be an issue with missing quotes around a template block."
    TRUNCATED_NOTE  = "(source not shown: file truncated)"

    # ansible-core's error layer re-scans the offending source line with one regex
    # heuristic for EVERY libyaml error (blanking single-line quoted values,
    # re-pointing colons): message and column come from it, not libyaml (#816).
    VALUE_LINE_RE     = /\A\s*(?:-\s+)*(?:[\w\s\[\]{}]+:\s+)?(?<value>.*)\z/
    QUOTED_VALUE_RE   = /\A\s*('[^']*'|"[^"]*")\s*\z/
    UNQUOTED_COLON_RE = /:(\z| )/

    # Reorders Crystal's YAML exception (context last) to Ansible's shape - context
    # first, capitalized, full-stopped (verified vs 2.19.4).
    def self.normalize(message : String) : String
      if match = message.match(/\A(.+?) at line \d+, column \d+, (while .+)\z/)
        problem = match[1]
        # libyaml appends a position to the context half as well
        # ("while parsing a flow sequence at line 2, column 10") -
        # Ansible shows the context without it.
        context = match[2].sub(/ at line \d+, column \d+\z/, "")
        "#{capitalize_first(context)} #{problem}."
      else
        stripped = message.sub(/ at line \d+, column \d+\z/, "")
        # Ansible upper-cases the first byte of the joined message and
        # leaves the rest alone (String#capitalize would lower-case it),
        # so libyaml's context-less problems ("did not find expected
        # <document start>") read capitalized too.
        capitalized = capitalize_first(stripped)
        capitalized.ends_with?(".") ? capitalized : "#{capitalized}."
      end
    end

    def self.capitalize_first(text : String) : String
      text.empty? ? text : "#{text[0].upcase}#{text[1..]}"
    end

    private def invalid_yaml_message : String
      "Invalid YAML in #{@path}: #{@detail} at line #{@line}, column #{@column}"
    end

    def initialize(@path : String, @content : String, cause : YAML::ParseException)
      @line = cause.line_number.to_i
      @column = cause.column_number.to_i
      @detail = self.class.normalize(cause.message || "invalid YAML")
      super(invalid_yaml_message)
    end

    # The quoting refusal has no libyaml cause at all: the file parses
    # fine here (and the position comes from the source map's
    # collection-as-key detection, not from a parse exception), so the
    # detail is Ansible's own message verbatim - no normalize.
    def initialize(@path : String, @content : String, line : Int32, column : Int32, @detail : String)
      @line = line
      @column = column
      super(invalid_yaml_message)
    end

    # Ansible echoes a tab in the offending source line as a single
    # space (verified by byte-diffing its output for a tab-indented file).
    private def echo(line : String) : String
      line.chomp.gsub('\t', ' ')
    end

    # The column ansible's colon heuristic reports for this error's own
    # source line, or nil when the heuristic does not fire (line past
    # EOF, a line holding only whitespace and a colon, a fully quoted
    # single-line value, or no space-or-EOL colon left once quoting is
    # accounted for).
    private def unquoted_colon_column : Int32?
      target_line = @content.lines[@line - 1]?
      return nil unless target_line
      return nil if target_line.lstrip.starts_with?(':')
      value_match = target_line.match(VALUE_LINE_RE)
      return nil unless value_match
      value = value_match["value"]
      fragment = value.match(QUOTED_VALUE_RE).try { |quoted| "." * quoted[0].size } || value
      return nil if fragment.empty?
      colon = fragment.match(UNQUOTED_COLON_RE)
      return nil unless colon
      value_match.begin(1) + colon.begin(0) + 1
    end

    def colon_error? : Bool
      !!unquoted_colon_column
    end

    private def bare_colon_error? : Bool
      detail.downcase.includes?(COLON_DETAIL) && !colon_error?
    end

    def tab_error? : Bool
      detail.downcase.includes?(TAB_DETAIL)
    end

    def quoting_error? : Bool
      detail == QUOTING_MESSAGE
    end

    # The text ansible's error layer builds for this failure (after its
    # heuristics over the offending source line), i.e. what follows
    # "YAML parsing failed: " in its output. Public because it is also the
    # str() of the parser error a per-task YAML load raises: an
    # include_vars load failure reports "message": "YAML parsing failed:
    # Tabs are usually invalid in YAML." - the heuristic text, never the
    # file path or libyaml's position.
    def ansible_message : String
      return COLON_MESSAGE if unquoted_colon_column
      return TAB_MESSAGE if tab_error?
      return QUOTING_MESSAGE if quoting_error?
      return self.class.capitalize_first(detail) if bare_colon_error?
      detail
    end

    # ansible-playbook's own layout, verified against ansible-core
    # 2.19.4:
    #
    #     [ERROR]: YAML parsing failed: <message>
    #     Origin: /abs/path.yml:1:9
    #
    #     1 this: is: bad: [
    #               ^ column 9
    #
    def render : String
      colon_column = unquoted_colon_column
      message = ansible_message
      # The heuristic re-points the Origin (and caret) at the colon it
      # found; every other error keeps libyaml's own position.
      column = colon_column || @column

      lines = @content.lines

      String.build do |io|
        io << ERROR_PREFIX << "YAML parsing failed: " << message << "\n"
        io << "Origin: " << File.expand_path(@path) << ":" << @line << ":" << column << "\n"
        io << "\n"

        if @line > lines.size
          # Ansible's wording when the reported position is past the
          # end of the file (an unterminated flow sequence reports the
          # line AFTER the last one).
          io << TRUNCATED_NOTE << "\n"
        else
          # Up to two lines of leading context, when there is one -
          # Ansible's SourceContext shows the two lines before the
          # offending one.
          gutter = @line.to_s.size
          if @line > 2
            ((Math.max(1, @line - 2))..(@line - 1)).each do |ctx|
              ctx_line = echo(lines[ctx - 1])
              io << ctx.to_s.rjust(gutter)
              io << " " << ctx_line unless ctx_line.empty?
              io << "\n"
            end
          elsif @line > 1 && (previous = lines[@line - 2]?)
            io << (@line - 1).to_s.rjust(gutter) << " " << echo(previous) << "\n"
          end

          prefix = "#{@line} ".rjust(gutter + 1)
          io << prefix << echo(lines[@line - 1]) << "\n"
          io << " " * (prefix.size + column - 1) << "^ column " << column << "\n"
        end

        # The quoting refusal reuses the colon error's whole worked-example
        # layout (same blank lines, same Should be: structure) with a
        # template-shaped example instead.
        example, fixed =
          if colon_column
            {"    raw: echo 'name: ansible'", "    raw: \"echo 'name: ansible'\""}
          elsif quoting_error?
            {"    raw: {{ some_var }}", "    raw: \"{{ some_var }}\""}
          else
            {nil, nil}
          end

        unless colon_column || quoting_error?
          # Ansible closes the block with a blank line. The colon
          # case below has its own trailing newline after the hint.
          io << "\n"
        end

        if example && fixed
          io << "\n\n"
          io << "For example:\n"
          io << "\n"
          io << example << "\n"
          io << "\n"
          io << "Should be:\n"
          io << "\n"
          io << fixed << "\n"
          # ansible-playbook emits one further blank line after the
          # hint block - verified by byte-diffing its output.
          io << "\n"
        end
      end
    end
  end

  # An unknown `strategy:`. Ansible reports it and exits 1, not the
  # parser-error 4 it uses for a malformed playbook. Real wraps it in an
  # Origin block at the play mapping (live-verified vs 2.21.6), so it
  # carries its pre-built render like its sibling OptionalRenderErrors
  # (issue #3484).
  class InvalidStrategyError < OptionalRenderError
    def exit_code : Int32
      1
    end
  end

  # A third-party strategy plugin that Ansible's loader would find but
  # this engine cannot execute (see PlaybookParser.strategy_plugin_source):
  # Python control-plane code driving Ansible's own iterator. Running the
  # play as linear instead changes its results whenever the plugin does
  # anything - a retry plugin turns a first-attempt failure into a
  # passing third attempt (issue #1657) - so the run stops at startup
  # rather than printing a warning nobody can act on. The message names
  # the retry fallback, whose env setting is the only opt-in to the
  # linear run.
  class UnexecutableStrategyPluginError < Exception
    include TypedRefusal

    def initialize(name : String, source : String)
      super("Strategy plugin '#{name}' (#{source}) cannot be executed by krikri-playbook; " \
            "set #{StrategyRetryFallback::RETRIES_ENV}=<n> to run this play as linear with each failed task retried <n> times, " \
            "or move the plugin's retries onto the tasks and use `strategy: linear`.")
    end
  end

  # A non-string free-form value on a meta: task (`meta: 5`, `meta: 3.5`,
  # `meta: [a]`). Ansible refuses it at playbook-load time with
  # mod_args.py's own AnsibleParserError - "[ERROR]: unexpected parameter
  # type in action: <class ...>", rc=4, with the task's Origin block
  # (live-verified vs 2.19.11). Strings, mappings and nulls parse fine
  # there and fail later, at strategy time (see TaskExecutor#execute_meta).
  class MetaActionTypeError < RenderedError
    def initialize(render : String)
      super(render, fallback: "unexpected parameter type in action")
    end
  end

  class Playbook
    property plays : Array(Play)
    property path : String

    def initialize(@path : String)
      @plays = [] of Play
    end

    def to_s(io : IO) : Nil
      io << "Playbook(#{@path}, #{@plays.size} plays)"
    end
  end

  # Raised for constructs ansible-core rejects at PARSE time. Bypasses the
  # graceful per-task/per-play rescues (correct only for our own unsupported-X)
  # and propagates to "Error parsing playbook:" rc=1 - as real refuses the
  # removed `include:` (robertdebock.awx, round 162) before anything runs.
  class RemovedActionError < OptionalRenderError
    def exit_code : Int32
      1
    end
  end

  # A pre-2.0 legacy top-level task attribute (`sudo`/`su`/`always_run`/
  # etc.) sitting alongside a real module key. ansible-core's
  # ModuleArgsParser refuses to even start the run with "[ERROR]:
  # conflicting action statements: <module>, <legacy_key>" - a genuine
  # PARSER error (rc=4), NOT the removed-action-plugin rc=1
  # RemovedActionError models (verified against ansible-core 2.19.4:
  # jdauphant.ssh-config's own `shell: ... always_run: true` task exits 4).
  class ConflictingActionStatementsError < OptionalRenderError
  end

  # A playbook document that is not a list of plays (a bare string, a
  # mapping). Ansible refuses it at playbook-load time with
  # "[ERROR]: A playbook must be a list of plays, got a <class '...'>
  # instead: <path>" plus the document's 1:1 Origin block, rc=4
  # (live-verified vs 2.19.11). Carries the fully rendered stderr block
  # for krikri-playbook.cr to print verbatim.
  class PlaybookNotListError < OptionalRenderError
    def initialize(message : String, render : String)
      super(message, render)
    end
  end

  # A playbook a static `import_playbook:` names but the loader cannot
  # find. real's DataLoader raises AnsibleFileNotFound, which the parser
  # turns into the whole-run refusal "[ERROR]: Unable to retrieve file
  # contents. ...", on STDERR with NO Origin block and the generic-error
  # rc=1 (live-verified vs 2.21.6). The render is that release's single
  # collapsed line, cause and remote_src hint included.
  class ImportedPlaybookFileNotFoundError < Exception
    include TypedRefusal
    getter render : String

    def initialize(path : String)
      expanded = File.expand_path(path)
      message = "Unable to retrieve file contents. #{NeedleLookup.not_found_clause(expanded, [] of String)}: " \
                "[Errno 2] No such file or directory: '#{expanded}' " \
                "If you are using a module and expect the file to exist on the remote, see the remote_src option."
      super(message)
      @render = "#{ERROR_PREFIX}#{message}\n"
    end
  end

  # Shared base for a path the loader found but could not read as a file.
  class UnreadableFileError < RenderedError
    def initialize(path : String, error : IO::Error, *,
                   unknown_fallback : String = "Unknown error",
                   path_after_unknown : Bool = true)
      detail = io_error_detail(error, path, unknown_fallback, path_after_unknown)
      message = "An error occurred while trying to read the file '#{path}': #{detail}"
      super("#{ERROR_PREFIX}#{message}\n", message)
    end

    private def io_error_detail(error : IO::Error, path : String,
                                unknown_fallback : String, path_after_unknown : Bool) : String
      if errno = error.os_error
        "[Errno #{errno.value}] #{errno.message || "Unknown error"}: '#{path}'"
      elsif path_after_unknown
        "#{error.message || unknown_fallback}: '#{path}'"
      else
        error.message || unknown_fallback
      end
    end
  end

  # A playbook path that exists but cannot be read as a file - a directory
  # is the reachable case. real's DataLoader raises AnsibleParserError,
  # "An error occurred while trying to read the file '<path>': [Errno N]
  # <strerror>: '<path>'", on STDERR with no Origin and parser-error rc=4
  # (live-verified vs 2.21.6).
  class ImportedPlaybookUnreadableError < UnreadableFileError
    def initialize(path : String, error : IO::Error)
      super(File.expand_path(path), error,
        unknown_fallback: "unknown error", path_after_unknown: false)
    end
  end

  # A playbook document that loads as None (empty or comment-only). real's
  # Playbook._load_playbook_data refuses it with "Empty playbook, nothing
  # to do: <path>" on STDERR, no Origin block, parser-error rc=4
  # (live-verified vs 2.21.6). This applies to the top-level playbook and
  # to one reached through import_playbook: alike.
  class EmptyPlaybookError < Exception
    include TypedRefusal
    getter render : String

    def initialize(path : String)
      path = File.expand_path(path)
      message = "Empty playbook, nothing to do: #{path}"
      super(message)
      @render = "#{ERROR_PREFIX}#{message}\n"
    end
  end

  # PlaybookInclude load refusals for an import_playbook: entry (all live-verified
  # vs 2.21.6): conflicting spellings rc=1; bad key/null/non-string/undefined
  # var rc=4 with the Origins noted at each raise site. Carries the rendered block.
  class ImportPlaybookEntryError < Exception
    include TypedRefusal
    getter render : String
    getter exit_code : Int32

    def initialize(message : String, @render : String, @exit_code : Int32 = 4)
      super(message)
    end
  end

  # A playbook that imports itself, directly or through a chain. Real has
  # no cycle guard: it recurses until CPython's recursion limit trips, then
  # the run dies with "[ERROR]: Unexpected Exception, this is probably a
  # bug: maximum recursion depth exceeded" plus a ~2600-line traceback and
  # rc=250 (live-verified vs 2.21.6). The traceback is Python frames of the
  # release and its interpreter, so this reproduces the visible [ERROR]
  # line and the exit code, not the frames; the plain regression test
  # (test/integration/import_playbook_recursion_test.cr) pins both.
  class ImportPlaybookRecursionError < Exception
    include TypedRefusal
    getter render : String
    getter exit_code : Int32

    def initialize
      message = "Unexpected Exception, this is probably a bug: maximum recursion depth exceeded"
      super(message)
      @render = "#{ERROR_PREFIX}#{message}\n"
      @exit_code = 250
    end
  end

  # `static:` beside a NON-include action: ModuleArgsParser resolves it as a
  # TaskInclude-only attribute, so nothing conflicts - real refuses it as an
  # invalid Task attribute rc=4 (live-verified vs 2.19.11), Origin at static:.
  class InvalidTaskAttributeError < RenderedError
    def initialize(message : String, render : String)
      super(render, message)
    end
  end

  # A task/play keyword VALUE real's load-time validation refuses by TYPE
  # (issue #2922). Two distinct shapes, both aborting before any play
  # banner:
  #  * Base.validate's isa='string' check ("The field 'name' is supposed
  #    to be a string type ...") is an AnsibleParserError - rc=4;
  #  * Base._load_tags' "tags must be specified as a list" is a plain
  #    AnsibleError - rc=1 (live-verified vs 2.21.6).
  # The render was built at the raise site, where the source map lives.
  class KeywordValueTypeError < RenderedError
    def initialize(render : String, exit_code : Int32 = 4)
      super(render, fallback: "invalid keyword value", exit_code: exit_code)
    end
  end

  # mod_args.parse's reserved-namespace refusal: a user task arg starting
  # `_ansible_` (other than a free-form action's) aborts the playbook load
  # with this bare [ERROR] line and rc=1 before any play banner.
  class InvalidReservedParamError < RenderedError
    def initialize(render : String, exit_code : Int32 = 1)
      super(render, fallback: "invalid reserved parameter", exit_code: exit_code)
    end
  end

  # A play-level key ansible-core's Play.FieldAttributes does not declare -
  # Base._validate_attributes refuses the whole playbook at load time
  # with "'<key>' is not a valid attribute for a Play", rc=4, the Origin
  # at the key (live-verified vs 2.21.6, issue #2694 for `become_pass:`).
  # Carries the rendered stderr block for krikri-playbook.cr to print
  # verbatim.
  class InvalidPlayAttributeError < OptionalRenderError
  end

  # A play with no `hosts:` key. Ansible's Play.post_validate refuses it as
  # a required field - "[ERROR]: The field 'hosts' is required but was not
  # set." with the play mapping's own Origin, parser-error rc=4 - and the
  # load of a playbook containing it never reaches execution, however
  # deeply the play is nested (a top-level play and one an import_playbook:
  # brings in alike, live-verified vs 2.21.6, issue #2781). Carries the
  # rendered stderr block for WholeRunLoadRefusal to print verbatim.
  class PlayHostsRequiredError < OptionalRenderError
  end

  # Bad include/include-role directive arguments, rejected at LOAD (rc=4, before
  # any banner): wrong value types, unknown options, missing name:/file:,
  # bad apply:. Per-shape wording is at the raise sites; this class carries the
  # rendered stderr block (Origin only when the raise carries obj=data).
  class IncludeDirectiveError < RenderedError
    def initialize(render : String)
      super(render, fallback: "invalid include directive arguments")
    end
  end

  # Task.preprocess_data's loop rewrite refusals (duplicate loop /
  # valueless with_*) - AnsibleError rc=1 with the task's Origin, NOT
  # the parser-error 4 the directive refusals above carry.
  class LoopPreprocessError < RenderedError
    def initialize(render : String)
      super(render, fallback: "invalid loop", exit_code: 1)
    end
  end

  # RoleDefinition._load_role_name's refusal for a role definition mapping
  # (a dict-form include_role:/import_role: name, or a `roles:` entry /
  # meta/main.yml dependency mapping) with no usable role:/name: value - an
  # AnsibleError (rc=1, no play banner), not the parser-error 4 of the
  # scalar "Invalid role definition".
  class DictRoleDefinitionError < RenderedError
    def initialize(render : String)
      super(render, fallback: "role definitions must contain a role name", exit_code: 1)
    end
  end

  # RoleInclude.load's refusal for a `roles:` entry (play-level, or a role's
  # own meta/main.yml `dependencies:` list) that is neither a string nor a
  # mapping: AnsibleParserError("Invalid role definition.", obj=data),
  # parser-error rc=4 with no play banner. The Origin block comes from the
  # offending VALUE - a scalar or sequence carries its tagged position (the
  # excerpt-and-caret block), a bare bool carries no tag at all and renders
  # "Origin: <unknown>" plus its Python repr, and a null value renders the
  # [ERROR] line alone (SourceContext.from_value returns None for None) -
  # live-verified vs 2.21.6 for int, bool, list and null entries.
  class InvalidRoleDefinitionError < RenderedError
    def initialize(render : String)
      super(render, fallback: "Invalid role definition.")
    end
  end

  # A roles:/dependencies: entry naming a role not found on disk: real refuses
  # the whole run immediately rc=1 (verified); typed so it is not softened into
  # a dropped play by the per-play rescue.
  class RoleNotFoundError < OptionalRenderError
    # The fully rendered stderr block is nil for raises from deeper in the
    # role loader (meta dependencies), which render message-only.

    # The declaring role's own dir, set only when this raise came from a
    # meta/main.yml DEPENDENCY load. #load_meta_dependencies reads it back to
    # tell a raise about the entry it is processing from a nested
    # dependency's own, already rendered one, instead of parsing the wording.
    property dependency_declaring_dir : String?

    def initialize(message : String, render : String? = nil, @dependency_declaring_dir : String? = nil)
      super(message, render)
    end

    def exit_code : Int32
      1
    end
  end

  # A role's meta/main.yml dependencies forming a cycle (a role listing
  # itself, or any A->B->A chain). Ansible loads meta dependencies
  # eagerly and recursively with NO cycle check - Role.load simply
  # recurses until it hits Python's recursion limit, and the
  # RecursionError surfaces as a whole-run refusal (rc=1, on STDERR,
  # with an Origin block at the dependency entry that closed the loop,
  # live-verified vs 2.19.11) regardless of allow_duplicates. A separate
  # class from RoleNotFoundError because the executor's include-role
  # rescue chain reroutes that one per task; a cycle is a load-time
  # refusal in Ansible, never a per-task skip.
  class RoleDependencyCycleError < OptionalRenderError
    # The render is attached by #load_meta_dependencies, which owns the
    # declaring role's meta/main.yml source map - the loader raise site
    # itself has no source context.
    def exit_code : Int32
      1
    end
  end

  # Role vars/defaults top level not a mapping: AnsibleParserError at role load,
  # single [ERROR]: line, rc=4, no Origin (live-verified vs 2.21.6, issue #1129).
  # <subdir>/main.yml wording is hardcoded. Carries the rendered line.
  class RoleVarsNotDictError < RenderedError
    def initialize(render : String)
      super(render, fallback: "role vars file must contain a dictionary of variables")
    end
  end

  # Static import paths may use only parse-time-known vars (never facts):
  # referencing one is a fatal load error rc=4 (verified minimal repro).
  # import_role: NAME failures are rc=1 instead (2.19.4) - hence separate
  # classes; both bypass the per-task rescue like RemovedActionError.
  class StaticImportRoleUndefinedError < OptionalRenderError
    def exit_code : Int32
      1
    end
  end

  # Static import_role: *_from: naming a missing role file: plain [ERROR]:,
  # no Origin, rc=4 (live-verified vs 2.19.11); no *_from: at all is fine.
  class RoleTasksFromFileError < Exception
    include TypedRefusal
  end

  # The same missing-<subdir>_from: failure for a DYNAMIC include_role:,
  # where real hits it while compiling the role at run time: the include
  # statement fails with the plain "[ERROR]: Could not find specified
  # file in role: <subdir>/<from>" line (no Origin block) and a fatal
  # result, halting the play for that host. See RoleLoader's
  # raise_if_role_from_missing.
  class RoleFromFileMissingError < Exception
  end

  # Literal vars_files: entry found but unreadable (a directory): DataLoader's
  # OSError is an AnsibleParserError rc=4 before any PLAY (live-verified vs
  # 2.21.6). A MISSING candidate is tolerated and keeps searching.
  class VarsFilesUnreadableError < UnreadableFileError
  end

  # vars_files: top level neither mapping nor list of mappings: rc=4 before any
  # PLAY (live-verified vs 2.21.6); Origin at the offending node, file-level
  # for bare number/bool nodes (issue #3444).
  class InvalidVarsFileError < RenderedError
    def initialize(render : String)
      super(render, fallback: "Invalid variable file contents.")
    end
  end

  class StaticImportUndefinedError < OptionalRenderError
    # The full [ERROR] block is nil when no source position is known -
    # krikri-playbook.cr then falls back to the generic parse-error print.
    # The message stays the plain text other rescue sites display.
    def print_refusal : Nil
      if render
        STDERR.print render
      else
        STDERR.puts "Error parsing playbook:".colorize(:red).bold
        STDERR.puts "  #{message}".colorize(:red)
      end
    end
  end

  abstract class StaticImportRefusalError < RenderedError
    def initialize(render : String)
      super(render, message_line(render), exit_code: 1)
    end

    # Single-line blocks use the whole render; a multi-line block keeps its
    # second line as the message, preserving the previous inherited shape.
    private def message_line(render : String) : String
      render.lines[1]? || render
    end
  end

  # Static import path resolving to a missing file: whole run aborts (verified
  # vs 2.19.11; lucascbeyeler.zimbra, round 900185). Byte shape is 2.21.6's
  # DataLoader AnsibleFileNotFound: [ERROR]: line, no Origin, rc=1.
  class StaticImportMissingFileError < StaticImportRefusalError
  end

  # A static import whose target EXISTS but cannot be read as a file (a
  # directory is the reachable case). ansible's DataLoader.load_from_file
  # turns the OSError into ONE "[ERROR]: An error occurred while trying
  # to read the file '<path>': [Errno 21] Is a directory: '<path>'" line
  # on stderr with parser-error rc=4, before any play output. Shares the
  # vars_files loader's UnreadableFileError render and rc=4 refusal.
  class StaticImportUnreadableFileError < UnreadableFileError
  end

  abstract class NonStringFileCrashError < RenderedError
    def initialize(render : String)
      super(render, render.lines[0], exit_code: 250)
    end
  end

  # Play-level static import with non-string `file:` scalar: real dies uncaught
  # (path_dwim len() TypeError, both tracebacks, rc=250; live-verified vs
  # 2.21.6, issues #934/#945/#1122) - counterfeited here. Role/block/nested
  # imports keep the missing-file render.
  class StaticImportNonStringFileError < NonStringFileCrashError
  end

  # A static import whose statement itself carries a `loop:`/`with_*:`
  # keyword. ansible-core rejects that at playbook load (helpers.py:
  # load_list_of_tasks, after TaskInclude.check_options) with
  # "You cannot use loops on 'import_tasks' statements." and parser-error
  # rc=4, before any play output - a loop belongs on include_tasks:. The
  # origin is the import statement's own mapping start, so the render is
  # built at the raise site where the source map lives.
  class StaticImportLoopError < IncludeDirectiveError
    def initialize(render : String? = nil)
      super(render || "#{ERROR_PREFIX}You cannot use loops on 'import_tasks' statements. You should use 'include_tasks' instead.\n")
    end
  end

  # ansible-core's Task._preprocess_with_loop raises plain AnsibleError
  # (rc=1, not the parser-error 4) for a with_*: lookup keyword that has
  # no value or that repeats a loop already assigned in the same
  # statement. Shares StaticImportMissingFileError's rc=1 render/exit
  # contract through StaticImportRefusalError; the render is the
  # [ERROR] + Origin block real prints.
  class StaticImportLoopPreprocessError < StaticImportRefusalError
  end

  # A static import whose target file does not contain a task list. Real's
  # DataLoader returns the parsed document and load_list_of_tasks refuses
  # a non-list with AnsibleParserError, rc=4 before any play output. An
  # empty document/collection is not refused - `if not data` warns
  # "file ... is empty and had no tasks to include" and carries on - so
  # only a truthy non-list reaches this class.
  class ImportedTasksNotListError < IncludeDirectiveError
  end

  # A role whose tasks/handlers entry file holds a truthy non-list
  # document. Real reaches it through the SAME assertion a static import
  # does, but Role._load_role_data wraps it in a parser error naming the
  # role and its default entry file, so the message differs even though
  # the origin block is identical - rc=4 with no play output for a
  # `roles:` entry, and after the include's TASK banner for
  # include_role: (live-verified vs 2.21.6). A falsy document is not
  # refused (real skips it with `if task_data:`), so only a truthy
  # non-list reaches this class.
  class RoleTasksNotListError < IncludeDirectiveError
  end

  # A static import whose list contains a non-mapping entry (a bare scalar
  # or a nested list). ansible-core's load_list_of_tasks asserts on it,
  # Block._load wraps that assertion into the "A malformed block was
  # encountered while loading block: ..." parser error, and the run
  # refuses with rc=4. The render carries the whole `ds` list's Python
  # repr, which real prints both in the message and as the offending
  # object below an "<unknown>" origin (import_tasks review, live-verified
  # vs 2.21.6).
  class MalformedImportedTasksError < IncludeDirectiveError
  end

  # Dynamic include_tasks: non-string `file:`: same uncaught path_dwim crash but
  # at RUN time after the banner, rc=250 no recap (issue #1125) - its own
  # strategy-frame render (cf. the static-import class).
  class IncludeTasksNonStringFileError < NonStringFileCrashError
  end

  # register: value not a legal identifier (validated RAW, never templated):
  # whole run refused rc=4 (verified vs 2.19.11); bypasses the per-task rescue.
  class InvalidRegisterError < OptionalRenderError
    # ansible-core prints the Origin of the register VALUE itself (the
    # opening quote) with a caused-by chain; nil renders message-only, as
    # the source-less raise sites always did.
  end

  # Unknown handler notified at RUN time (TaskExecutor#notify_handlers): real
  # aborts rc=1 no recap - but only if the task actually fires (ok/skipped
  # tasks notify nothing; verified vs 2.19.4). Parse-time sweep was wrong both ways.
  class HandlerNotFoundError < Exception
    include TypedRefusal
  end

  # Tombstoned-removed names only: parse-time rc=4 refusal (verified vs 2.19.4,
  # even behind when:false). Unimplemented modules do NOT raise here - lazy
  # unavailable_module flow (round 811000); library/ modules still run.
  class UnresolvedModuleError < OptionalRenderError
    # ansible-core renders the couldn't-resolve refusal with an Origin block
    # when the source position is known; nil renders message-only, as the
    # source-less raise sites always did.
  end

  # Tombstone with its own removal message: load refusal rc=1 (not rc=4; probed
  # vs 2.19.11), even behind when:false. Carries [ERROR]+Origin render; nil
  # renders message-only. Render/initialize inherited from UnresolvedModuleError.
  class RemovedModuleError < UnresolvedModuleError
    def exit_code : Int32
      1
    end
  end

  # Parser for Ansible YAML playbooks
  class PlaybookParser
    # The fiber the CLI itself runs on: it is the only fiber whose
    # statically-imported notices are ever drained and printed (the CLI
    # parses on this fiber and drains once, after the load, at -vv; a
    # notice recorded by a run-time include_tasks/include_role parse on a
    # worker fiber is never printed today), so an outermost scope ending
    # on any other fiber discards its notices with its collector instead
    # of leaking a fiber-keyed entry for the rest of the run.
    @@main_fiber = Fiber.current

    # One parse run's warning state (issue #3288): per-fiber collector (concurrent
    # parses never share buffers); dedup sets are per-RUN, process-wide under one
    # mutex, FIFO-bounded.
    class WarningCollector
      RESERVED_DEDUP_LIMIT = 4096

      property buffers = [] of String
      property notices = [] of String

      # Dedup insertion under the shared mutex: true when *text* was new.
      # The sets stay bounded by evicting the oldest entries (insertion
      # order, Set#first) past the limit; a re-printed warning long after
      # eviction is the accepted trade against unbounded growth. An
      # optional *guard* runs under the same lock, only for a text the
      # store has never seen, so a caller can fold its own per-scope
      # check (and marking) into the same atomic step.
      def self.dedup_add?(store : Set(String), mutex : Mutex, text : String, guard : Proc(Bool)? = nil) : Bool
        mutex.synchronize do
          return false if store.includes?(text)
          return false if guard && !guard.call
          store << text
          while store.size > RESERVED_DEDUP_LIMIT
            store.delete(store.first)
          end
          true
        end
      end
    end

    @@warning_dedup_mutex = Mutex.new
    @@warning_dedup_immediate = Set(String).new
    @@warning_dedup_tags = Set(String).new
    @@warning_dedup_toplevel = Set(String).new
    @@warning_collectors = {} of Fiber => WarningCollector

    # The current fiber's collector, created on first use. Callers that
    # only ever run inside a collecting scope reuse that scope's frame;
    # runtime includes (parse_tasks outside any outer parse) create a
    # fresh one for their own scope.
    def self.warning_collector : WarningCollector
      @@warning_collectors[Fiber.current] ||= WarningCollector.new
    end

    # The current fiber's collector if one exists, without creating one:
    # reads outside any scope must not leave an entry behind.
    def self.current_warning_collector : WarningCollector?
      @@warning_collectors[Fiber.current]?
    end

    # Drops the current fiber's collector once its outermost scope has
    # ended (buffers empty), discarding any notices it still holds -
    # except on the CLI fiber, whose notices the CLI is still going to
    # drain and print. So a finished worker-fiber parse leaves nothing
    # behind for the next parse on that fiber, and the fiber-keyed map
    # does not itself grow one entry per fiber forever.
    private def self.release_warning_collector_if_idle : Nil
      collector = @@warning_collectors[Fiber.current]?
      return unless collector
      return unless collector.buffers.empty?
      return if !collector.notices.empty? && Fiber.current == @@main_fiber
      @@warning_collectors.delete(Fiber.current)
    end

    # Ansible's load_list_of_blocks displays "statically imported:
    # <path>" (display.vv, so -vv and above) once per import_tasks: file
    # it loads, in load order, before descending into the file's own
    # nested imports. The parser records one notice per successful static
    # import; the CLI drains and prints them at -vv alongside the rest of
    # Ansible's startup banner output.
    def self.record_static_import(path : String) : Nil
      warning_collector.notices << "statically imported: #{path}"
    end

    def self.drain_static_import_notices : Array(String)
      collector = current_warning_collector
      return [] of String unless collector
      notices = collector.notices.dup
      collector.notices.clear
      release_warning_collector_if_idle
      notices
    end

    # Bound check for the tests (issue #3288): live fiber-keyed collectors.
    def self.warning_collector_count : Int32
      @@warning_collectors.size
    end

    # Bound check for the tests (issue #3288): total dedup entries kept.
    def self.reserved_dedup_size : Int32
      @@warning_dedup_mutex.synchronize do
        @@warning_dedup_immediate.size + @@warning_dedup_tags.size + @@warning_dedup_toplevel.size
      end
    end

    # Non-module task keywords parse_task skips (bare + FQCN + legacy structural
    # spellings), built once as a Set. become_pass: deliberately absent - not a
    # task field, so real refuses it as conflicting (live-verified, issue #2694).
    SPECIAL_KEYS = begin
      keys = Set{
        "name", "when", "register", "ignore_errors", "check_mode",
        "diff", "become", "become_user", "become_method", "become_flags",
        "become_exe", "tags", "args", "listen", "with_items", "loop",
        # `timeout:` is a real task keyword in ansible-core (per-task
        # time limit; ansibleguy.addons_nftables/sw_mailcow round
        # 2300479/2300709) - accepted but NOT enforced: the executor has no
        # per-task wall-clock watchdog, so like other unenforced keywords
        # it parses and is otherwise ignored.
        "timeout",
        "with_dict", "with_fileglob", "with_file", "with_first_found", "with_nested", "with_together", "with_sequence",
        "with_flattened", "with_community.general.flattened", "with_subelements", "with_indexed_items", "until", "retries", "delay",
        "with_community.general.filetree",
        # Bare `with_filetree:` - Ansible resolves the bare legacy spelling
        # to community.general's filetree lookup (ipr-cnrs.xymon_server,
        # "Ensure /etc directory structure exists" tasks).
        "with_filetree",
        "loop_control", "notify", "changed_when", "failed_when", "delegate_to", "delegate_facts", "run_once", "any_errors_fatal", "connection",
        # `collections:` - a real task keyword (the collections a task's
        # bare module names resolve through, play/block/task scope),
        # not a module; leaving it out made any task carrying one die
        # as "conflicting action statements: <module>, collections".
        "collections",
        "async", "poll", "vars", "environment", "no_log", "module_defaults", "ignore_unreachable", "throttle", "remote_user", "debugger",
        # `port:` - a real Base FieldAttribute (connection port) at play,
        # block and task scope, not a module. Listing it keeps it from
        # being read as a second action key beside the real module.
        "port",
        "block", "rescue", "always", "import_tasks", "include_tasks", "include_role",
        "import_role", "meta", "include_vars",
      }
      keys.to_a.each { |k| keys.add("ansible.builtin.#{k}") }
      keys.add("ansible.legacy.import_tasks")
      keys.add("ansible.legacy.include_tasks")
      keys.add("ansible.legacy.include_role")
      keys.add("ansible.legacy.include_vars")
      keys.add("ansible.legacy.meta")
      keys
    end

    # Keys ansible's ModuleArgsParser treats as task attributes even though
    # SPECIAL_KEYS does not list them: mod_args adds `static:` (the pre-2.0
    # include hint) and both directive keys to Task/Handler's own field
    # attributes, and `loop_with:` is a Task field attribute too.
    NON_ACTION_TASK_KEYS = Set{"static", "loop_with", "action", "local_action"}

    # The include/import family's own directive keys, in every spelling
    # #directive accepts. Unlike every other SPECIAL_KEYS entry these ARE the
    # task's action for ansible's ModuleArgsParser, so a stray sibling key
    # beside one of them is that parser's "conflicting action statements"
    # rather than the include class's own attribute refusal (issue #2931).
    INCLUDE_DIRECTIVE_KEYS = begin
      keys = Set{"include_tasks", "include_role", "import_tasks", "import_role"}
      keys.to_a.each do |k|
        keys.add("ansible.builtin.#{k}")
        keys.add("ansible.legacy.#{k}")
      end
      keys
    end

    # Raises UnresolvedModuleError only for tombstoned names (Ansible's exact
    # wording; source spelling echoed). The RESOLVED FQCN is consulted too, and
    # unresolved names get the builtin-runtime redirect hop (issue #8).
    # source_*/prefix build the RemovedModuleError render where available.
    def self.raise_unresolvable_module_error(as_written : String, resolved : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, prefix : String = "") : Nil
      # A templated module name resolves (or fails) at run time, never
      # here - the raw `{{ }}` text is not an unresolvable name.
      return if as_written.includes?("{{")
      # An external module plugin (issue #1755) shadows a BARE tombstoned
      # name exactly like a role's own `library/<name>` source does:
      # supplying your own implementation of a module Ansible removed is a
      # normal reason to build one. Deliberately bare names only - the same
      # narrowing the library/ escape above documents, since real refuses an
      # FQCN tombstone (`community.general.docker_service`, ...) at load no
      # matter what the controller has locally.
      return if !as_written.includes?('.') && RuntimePluginRegistry.registered?(as_written)

      name = as_written
      tombstoned = REMOVED_MODULE_TOMBSTONES.has_key?(as_written)
      if !tombstoned && resolved && resolved != as_written &&
         REMOVED_MODULE_TOMBSTONES.has_key?(resolved)
        name = resolved
        tombstoned = true
      end

      if custom = tombstoned ? REMOVED_MODULE_TOMBSTONES[name]? : nil
        raise RemovedModuleError.new(custom,
          origin_error_render(custom, source_file, source_map, prefix))
      end

      if resolved.nil? && (target = redirected_tombstone_name(as_written))
        if custom = REMOVED_MODULE_TOMBSTONES[target]?
          raise RemovedModuleError.new(custom,
            origin_error_render(custom, source_file, source_map, prefix))
        end
      end

      return unless tombstoned
      raise_unresolved_module_refusal(as_written, source_file, source_map, prefix)
    end

    # Whether real's load-time loader would refuse this module/action name
    # as a tombstoned removal - the as-written or resolved spelling, or (for
    # a name krikri does not resolve natively) the builtin-runtime redirect
    # target. Same verdict as raise_unresolvable_module_error (modulo its
    # early returns for templated names and registered bare plugins);
    # that one needs the removal NAME to pick its message, this one only the
    # verdict, for callers that must not raise (a legacy action:/
    # local_action: directive is never resolved at load, see
    # definitively_unresolvable_name?).
    private def self.tombstoned_module?(as_written : String, resolved : String?) : Bool
      return true if REMOVED_MODULE_TOMBSTONES.has_key?(as_written)
      return true if resolved && resolved != as_written && REMOVED_MODULE_TOMBSTONES.has_key?(resolved)
      resolved.nil? && !redirected_tombstone_name(as_written).nil?
    end

    # The builtin-runtime redirect hop for a BARE name krikri does not
    # resolve natively: the redirect table's keys are bare leaf names (the
    # builtin runtime's only dotted modules keys are the .ps1 Windows
    # variants), so the builtin/legacy qualifications real also folds away
    # are stripped first. Returns the tombstoned target FQCN, else nil.
    private def self.redirected_tombstone_name(as_written : String) : String?
      leaf = as_written
      leaf = leaf["ansible.builtin.".size..] if leaf.starts_with?("ansible.builtin.")
      leaf = leaf["ansible.legacy.".size..] if leaf.starts_with?("ansible.legacy.")
      return nil if leaf.empty? || leaf.includes?('.')
      target = CollectionIndex.builtin_module_redirect(leaf) || return nil
      target_parts = target.split('.')
      return nil unless target_parts.size >= 3 &&
                        CollectionIndex.known_collection?(target_parts[0], target_parts[1])
      REMOVED_MODULE_TOMBSTONES.has_key?(target) ? target : nil
    end

    # Whether real's loader would fail to find this module/action name
    # outright, as opposed to merely finding nothing here because krikri has
    # not ported it: a tombstoned removal, a reference_resolves? verdict of
    # resolves: false, an FQCN whose namespace.collection the capture never
    # saw at all, or a name the PINNED collection release ships neither half
    # of. A nil verdict stays undecidable - the controller may well have the
    # module installed - and only a legacy action:/local_action: directive
    # asks, because that is the one task shape real resolves per host at run
    # time (see Task#unresolvable_directive_module).
    private def self.definitively_unresolvable_name?(module_name : String,
                                                     resolved : String?,
                                                     resolution : CollectionIndex::Resolution,
                                                     adjacent_root : String?) : Bool
      return true if tombstoned_module?(module_name, resolved)
      return false if resolved
      return true if resolution[:resolves] == false
      parts = module_name.split('.')
      if resolution[:resolves].nil? && parts.size >= 3
        ns, coll = parts[0], parts[1]
        return true if ns != "ansible" &&
                       !CollectionIndex.known_collection?(ns, coll) &&
                       !CollectionIndex.playbook_collection?(ns, coll, adjacent_root)
      end
      if parts.size >= 3 && CollectionIndex.pinned_release_ships_nothing?(module_name)
        return true unless CollectionIndex.playbook_collection?(parts[0], parts[1], adjacent_root)
      end
      false
    end

    # THE emitter for definite-miss load refusals ("couldn't resolve module/action",
    # rc=4 + Origin; live-verified vs 2.19.11): one wording/render/raise shape
    # for every miss kind so call sites cannot drift. Source-less callers stay bare.
    private def self.raise_unresolved_module_refusal(as_written : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : NoReturn
      message = "couldn't resolve module/action '#{as_written}'. " \
                "This often indicates a misspelling, missing collection, or incorrect module path."
      render = nil
      if source_file && source_map && source_map.at?(prefix)
        render = origin_error_render(message, source_file, source_map, prefix)
      end
      raise UnresolvedModuleError.new(message, render)
    end

    # A bare/ansible.legacy. name served by library/<name> resolves BEFORE any
    # collection lookup: no tombstone, no redirect deprecation (issues #724/#2329;
    # live-verified vs 2.21.6). Core ACTION-plugin names are exempt (loader order).
    def self.bare_name_with_library_source?(module_name : String, role_path : String?, playbook_dir : String?) : Bool
      name = legacy_namespace_leaf(module_name) || module_name
      !name.includes?('.') &&
        !CollectionIndex.builtin_action_plugin?(name) &&
        CollectionIndex.library_module?(name, role_path, playbook_dir)
    end

    # Whether a name krikri's tables call unresolvable is answered by
    # something this engine does not model as a collection plugin: a role's
    # or playbook's own `library/` source (which shadows a collection), an
    # external module plugin (issue #1755), or the PLAYBOOK-ADJACENT
    # `collections/` tree a round hard-links beside its entry playbook. Real's
    # loader searches all of those, so none of them is the load-time miss its
    # couldn't-resolve refusal is for.
    private def self.unresolved_name_escape?(module_name : String, role_path : String?,
                                             playbook_dir : String?, adjacent_root : String?) : Bool
      return true if bare_name_with_library_source?(module_name, role_path, playbook_dir)
      return true if RuntimePluginRegistry.registered?(module_name)

      adjacent_collection_answers?(module_name, adjacent_root)
    end

    # Whether that adjacent tree answers the name: the collection itself for an
    # FQCN, or - for a bare name - a release shipping the module/action file or
    # the redirect target's own collection. The last half is the presence-only
    # test the redirect refusals above use, whose comment covers the accepted
    # release-version limit.
    private def self.adjacent_collection_answers?(module_name : String, adjacent_root : String?) : Bool
      parts = module_name.split('.')
      return CollectionIndex.playbook_collection?(parts[0], parts[1], adjacent_root) if parts.size >= 3
      return true if CollectionIndex.playbook_tree_provides_module?(module_name, adjacent_root)
      return false unless target = CollectionIndex.builtin_module_redirect(module_name)
      CollectionIndex.playbook_collection_provides?(target, adjacent_root)
    end

    # Ansible validates `register:`'s value as a variable-name
    # identifier at task-load time and refuses the whole run for anything
    # else - see InvalidRegisterError's own comment. The value is checked
    # RAW: Ansible never templates a register: value, so
    # `register: '{{ var }}'` is rejected whatever var resolves to
    # (webbylab.sources, round 900914).
    REGISTER_NAME_RULES = "Variable names must be strings starting with a letter or underscore character, " \
                          "and contain only letters, numbers and underscores."

    def self.validate_register_name(value : String, source_file : String? = nil, source_map : YamlSourceMap? = nil, prefix : String = "", native : YAML::Any? = nil) : Nil
      # A register: dict is Ansible's projection form (`register: {foo:
      # bar}` binds foo to bar's lookup); its KEYS are validated by
      # validate_variable_name too, at their own positions (live-verified
      # vs 2.21.6). A valid dict returns here and keeps the projections,
      # whose execution this engine models separately.
      # register: null is no register at all in real (`if value is
      # None: return` in Task._validate_register) - the task runs, it
      # does not refuse.
      return if native && native.raw.nil?
      if native && (mapping = native.as_h?)
        mapping.each_key do |key|
          validate_register_name(register_key_text(key), source_file, source_map, prefix, key)
        end
        return
      end
      # A non-string native is always invalid (validate_variable_name
      # requires isinstance str) even when its text happens to read as an
      # identifier - `register: true` stringifies to "true", which the
      # identifier test alone would wave through.
      early_type = register_name_type(native, value)[0]
      return if early_type.nil? && register_identifier?(value)

      # validate_variable_name reports f'name {name!r}' (backslash doubled, quote
      # switching; devnullcake.redhat-subscription, issue #1218) and names the type
      # for non-strings (issue #2673); bool/None lose their Origin tag (2.21.6).
      type_name, display = register_name_type(native, value)
      invalid = Krikri.invalid_variable_name_text(display, type_name, ->(text : String) { ResultDisplay.python_repr_string(text) })
      message = "Invalid 'register' specified: #{invalid} #{REGISTER_NAME_RULES}"
      # Ansible prints the Origin of the register VALUE (the opening
      # quote), not the task's own mapping, with a caused-by chain: the
      # task-level "Invalid 'register' specified." refusal causing the
      # bare variable-name error, whose help text carries the
      # variable-name rules. Same two-segment shape as
      # static_import_undefined_render.
      render = nil
      if source_file && source_map && (pos = source_map.at?("#{prefix}/register"))
        origin = ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1])
        help = REGISTER_NAME_RULES
        cause_node = case type_name
                     when "bool"
                       ErrorBlock::Node.new(invalid, source_context: unknown_origin_excerpt(display), help_text: help)
                     when "NoneType"
                       ErrorBlock::Node.new("#{invalid} #{help}")
                     else
                       ErrorBlock::Node.new(invalid, source_context: origin, help_text: help)
                     end
        node = if type_name == "bool"
                 ErrorBlock::Node.new("Invalid 'register' specified.", source_context: unknown_origin_excerpt(display))
               else
                 ErrorBlock::Node.new("Invalid 'register' specified.", source_context: origin)
               end
        node.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause_node)
        render = "[ERROR]: " + ErrorBlock.format_event(node)
      end
      raise InvalidRegisterError.new(message, render)
    end

    # The wire text of one register-projection key: its Python str()
    # spelling for the scalar key types (bool -> "True"), the YAML text
    # otherwise (a date key cannot be a projection name anyway - it
    # refuses by type).
    private def self.register_key_text(key : YAML::Any) : String
      case raw = key.raw
      when Bool then python_bool_text(raw)
      when Nil  then "None"
      else           key.to_s
      end
    end

    # validate_variable_name's (type name, display text) for a register
    # literal: a string value has no type name and displays as itself;
    # a non-string scalar displays through Python str() (bool -> "True",
    # None -> "None") and names its native type; a container or a YAML
    # timestamp names 'list'/'dict'/'date'/'datetime' and displays
    # nothing (the refusal drops its name entirely).
    private def self.register_name_type(native : YAML::Any?, value : String) : {String?, String}
      return {nil, value} unless native
      case raw = native.raw
      when Int64, Int32 then {"int", raw.to_s}
      when Float64      then {"float", PyDump.py_float_repr(raw).downcase}
      when Bool         then {"bool", python_bool_text(raw)}
      when Nil          then {"NoneType", "None"}
      when Time
        # A bare date renders date-only through Python's str(); any
        # time part (even midnight) is a datetime - decide from the
        # Python text, never Crystal's Time#to_s (which appends a UTC
        # suffix to a bare date too).
        {Krikri.python_yaml_time_text(raw).size > 10 ? "datetime" : "date", value}
      when Array then {"list", value}
      when Hash  then {"dict", value}
      else            {nil, value}
      end
    end

    # Python's str.isidentifier semantics, which is what Ansible's
    # own check (validate_variable_names) ultimately rests on: first
    # character a letter or underscore, the rest letters, digits or
    # underscores.
    private def self.register_identifier?(value : String) : Bool
      return false if value.empty?

      value.chars.each_with_index do |char, index|
        return false unless char.letter? || char == '_' || (index > 0 && char.number?)
      end

      true
    end

    # Deliberately no "krikri hasn't implemented this" sibling: the
    # executor's lazy reachable_unavailable_modules machinery owns that
    # verdict (round 811000, KNOWN_MISSING.md).

    # Resolves a module key to its AVAILABLE_PLUGINS entry: FQCN/pseudo unchanged,
    # else collections: scope first (external module/file/action plugin; issues
    # #1757/#2816/#2821), then MODULE_SEARCH_COLLECTIONS / builtin redirect. nil if none.
    def self.resolve_module_name(raw : String, collections : Array(String)? = nil,
                                 collection_root : String? = nil) : String?
      if collections && !raw.includes?('.')
        # Real resolves the ACTION handler first, scope then core: a scoped action plugin
        # wins over core's (live-verified vs 2.21.6) and core action beats a scoped
        # module file (#2816). No action plugin anywhere falls through to modules.
        return nil if scoped_collection_action_plugin?(raw, collections, collection_root)
        unless CollectionIndex.builtin_action_plugin?(raw)
          claimed, target = scoped_collection_module_name(raw, collections, collection_root)
          return target if claimed
        end
      end
      return MODULE_ALIASES[raw] if MODULE_ALIASES.has_key?(raw)
      return raw if AVAILABLE_PLUGINS.includes?(raw)
      # An external module plugin (issue #1755) is registered, not compiled
      # in: resolving it here is the whole of "registration" - the task is
      # left with a real module name, so `Task#unavailable_module` is never
      # set and the task is dispatched rather than skipped.
      return raw if RuntimePluginRegistry.registered?(raw)

      # ansible.legacy.<leaf> is the pre-collections lookup (legacy paths + builtin
      # redirect), never a collection FQCN. Unresolved leaves take the unavailable
      # flow, whose py runner finds library/<leaf> (issue #2791).
      if leaf = legacy_namespace_leaf(raw)
        if target = legacy_builtin_target(leaf)
          return target
        end
      end

      # A spelling ansible-core's own ansible_builtin_runtime.yml redirects
      # onto a module that moved out of ansible-core: real's loader chases
      # that hop and RUNS the target module, so the task must not be dropped
      # as an unavailable plugin. One shared lookup over the baked redirect
      # table, instead of a hand-copied MODULE_ALIASES pair per moved module
      # (issue #2341, darkwizard242.serverspec's `ansible.builtin.gem:`).
      if target = builtin_runtime_redirect_target(raw)
        return target
      end

      if collections
        collections.each do |collection|
          qualified = "#{collection}.#{raw}"
          return qualified if RuntimePluginRegistry.registered?(qualified)
        end
      end

      MODULE_SEARCH_COLLECTIONS.each do |collection|
        qualified = "#{collection}.#{raw}"
        return qualified if AVAILABLE_PLUGINS.includes?(qualified)
      end

      # Real chases a module's FULL redirect chain - ansible-core's own
      # runtime routing and then the target collection's plugin_routing -
      # before loading anything, so a bare name like `ec2_group:`
      # (amazon.aws.ec2_group -> amazon.aws.ec2_security_group) runs the
      # target module this engine implements (issue #3226).
      if target = redirect_chain_plugin_target(raw)
        return target
      end

      # An FQCR with subdir segments runs the RESOURCE module of that
      # collection, not a module named after the whole dotted leaf: real
      # executes plugins/modules/<resource>.py for
      # `ns.coll.subdir.resource`, so it maps onto this engine's own
      # plugin for the same `ns.coll.<resource>` name. Only when krikri's
      # captured collection tree really resolves it (see
      # CollectionIndex.fqcr_subdir_resolves?) - a subdir or resource the
      # captured release lacks is not something real would run either, and
      # this engine must not invent a module for it.
      if canonical = collection_subdir_module_name(raw)
        return canonical if AVAILABLE_PLUGINS.includes?(canonical)
      end

      nil
    end

    # ansible.builtin/ansible.legacy are the fallback resolution path, not
    # playbook-adjacent collection trees.
    private def self.builtin_or_legacy_collection?(collection : String) : Bool
      collection == "ansible.builtin" || collection == "ansible.legacy"
    end

    private def self.builtin_or_legacy_collection?(parts : Array(String)) : Bool
      parts.size >= 2 && parts[0] == "ansible" && (parts[1] == "builtin" || parts[1] == "legacy")
    end

    # Whether one of the task's scoped collections answers the bare module
    # name *raw*, and the module name to run for it.
    #
    # The claimed flag exists because a collection that ships a module FILE
    # this engine has no native plugin for must stop the search and leave the
    # name unresolved: the task then takes the unavailable-module path, whose
    # PythonModuleRunner lookup runs that file on the target (real runs it
    # too). Falling through to the builtin name instead is exactly the
    # divergence of issue #2816 - the collection's `ping` lost to core's.
    private def self.scoped_collection_module_name(raw : String, collections : Array(String),
                                                   collection_root : String?) : {Bool, String?}
      collections.each do |collection|
        parts = collection.split('.')
        next if parts.size < 2
        # ansible.builtin/ansible.legacy ARE the fallback path, and no
        # playbook-adjacent tree sits under those names.
        next if builtin_or_legacy_collection?(parts)
        qualified = "#{collection}.#{raw}"
        return {true, qualified} if RuntimePluginRegistry.registered?(qualified) ||
                                    AVAILABLE_PLUGINS.includes?(qualified)
        return {true, nil} if collection_ships_module?(collection, raw, collection_root)
      end
      {false, nil}
    end

    # Does one of the task's scoped collections ship
    # `plugins/action/<raw>.py`? Such a name is resolved by real's ACTION
    # loader, so the task must stay unresolved here and take the
    # unavailable-module path, whose action-plugin lookup runs that file on
    # the controller. It outranks both core's action plugins and every
    # module, and the first collection in scope that ships one answers the
    # name (issue #2821).
    private def self.scoped_collection_action_plugin?(raw : String, collections : Array(String),
                                                      collection_root : String?) : Bool
      collections.any? do |collection|
        parts = collection.split('.')
        next false if parts.size < 2
        next false if builtin_or_legacy_collection?(parts)
        collection_ships_plugin?(collection, raw, collection_root, "action")
      end
    end

    # Does the playbook-adjacent tree ship `plugins/modules/<leaf>.py` for
    # *collection*? That tree is the only collection input this engine reads
    # (see CollectionIndex's header and KNOWN_MISSING.md): installed
    # collections are never consulted, so a controller-installed release
    # cannot make a name resolve here.
    private def self.collection_ships_module?(collection : String, leaf : String,
                                              collection_root : String?) : Bool
      collection_ships_plugin?(collection, leaf, collection_root, "modules")
    end

    private def self.collection_ships_plugin?(collection : String, leaf : String,
                                              collection_root : String?, kind : String) : Bool
      dir = collection_tree_dir(collection, collection_root) || return false
      File.file?(File.join(dir, "plugins", kind, "#{leaf}.py"))
    end

    # `<dir>/collections/ansible_collections` - the adjacent-tree root
    # every collection lookup builds on (issue #3285 dedup).
    private def self.collections_tree_root(dir : String) : String
      File.join(dir, "collections", "ansible_collections")
    end

    # `<root>/collections/ansible_collections/<ns>/<coll>` for a two-part
    # collection name, nil when the root is unknown.
    private def self.collection_tree_dir(collection : String, collection_root : String?) : String?
      root = collection_root || return nil
      parts = collection.split('.')
      return nil if parts.size < 2
      File.join(collections_tree_root(root), parts[0], parts[1])
    end

    # The builtin-runtime redirect target for ansible.builtin./ansible.legacy. names
    # (or nil). Bare names try MODULE_SEARCH_COLLECTIONS first (bare yum: stays
    # native); qualified spellings reach a plugin only through this hop.
    private def self.builtin_runtime_redirect_target(raw : String) : String?
      parts = raw.split('.')
      return nil unless parts.size >= 3 && parts[0] == "ansible"
      return nil unless builtin_or_legacy_collection?(parts)
      redirect_chain_plugin_target(raw)
    end

    # The plugin this engine runs for a name whose redirect chain ends on
    # an implemented module, nil when the chain is a no-op or ends on
    # something unported. Shared by the builtin-namespace, legacy and
    # general bare/collection spelling paths so real's full chain (both
    # routing tables) is followed in one place.
    private def self.redirect_chain_plugin_target(raw : String) : String?
      target = CollectionIndex.module_redirect_chain(raw)
      return nil if target == raw
      return target if AVAILABLE_PLUGINS.includes?(target) || RuntimePluginRegistry.registered?(target)
      nil
    end

    # The single leaf of an `ansible.legacy.<leaf>` spelling, nil for every
    # other shape. Real's loader only strips this exact three-part prefix
    # and then looks for a plugin named `<leaf>`; anything longer is just
    # an unresolvable dotted name there too.
    private def self.legacy_namespace_leaf(raw : String) : String?
      parts = raw.split('.')
      return nil unless parts.size == 3 && parts[0] == "ansible" && parts[1] == "legacy"
      parts[2]
    end

    # The ansible-core plugin a legacy-namespace leaf names: its builtin
    # module/action spelling first (real's legacy path ends at the builtin
    # package), then the ansible_builtin_runtime.yml redirect chain real
    # tries last-ditch as `ansible.builtin.<leaf>` (`ansible.legacy.gem:`
    # reaches community.general.gem that way, live-verified vs 2.21.6).
    # Third-party collection search paths are deliberately absent: real's
    # legacy lookup never scans them (`ansible.legacy.docker_compose_v2:`
    # is a couldn't-resolve refusal there).
    private def self.legacy_builtin_target(leaf : String) : String?
      qualified = "ansible.builtin.#{leaf}"
      return qualified if AVAILABLE_PLUGINS.includes?(qualified)
      if target = builtin_runtime_redirect_target(qualified)
        return target
      end
      nil
    end

    # Whether *name* is one of the spellings of ansible's raw: action. Raw's
    # args handling differs from the module it is aliased onto here (it is a
    # bare action plugin that reads only `_raw_params`/`executable`) - see
    # the parse_task filter that uses this.
    private def self.raw_action_name?(name : String) : Bool
      name == "raw" || name == "ansible.builtin.raw" || name == "ansible.legacy.raw"
    end

    # The canonical `ns.coll.resource` real's loader actually runs for an
    # FQCR whose extra segments are plugintype SUBDIRS
    # (`community.general.locale_gen.locale_gen`, issue #1253), or nil
    # when the name is not one or krikri's captured collection tree does
    # not resolve it.
    private def self.collection_subdir_module_name(raw : String) : String?
      parts = raw.split('.')
      return nil if parts.size < 4
      return nil unless CollectionIndex.fqcr_subdir_resolves?(raw)
      "#{parts[0]}.#{parts[1]}.#{parts[-1]}"
    end

    # default_become/-user are the CLI -b/--become BASE defaults every play/block/
    # task inherits (cliargs_deferred_get) - parse inputs because become resolves
    # while parsing (issue #1479). import_chain: true cycles refused; diamonds reload.
    def self.parse(path : String, default_become : Bool = false, default_become_user : String? = nil,
                   import_chain : Array(String) = [] of String,
                   default_collection : CollectionDefaultScope? = nil) : Playbook
      collecting_reserved_warnings do
        unless File.exists?(path)
          raise ImportedPlaybookFileNotFoundError.new(path)
        end
        expanded_path = File.expand_path(path)
        raise ImportPlaybookRecursionError.new if import_chain.includes?(expanded_path)

        # Only the top-level load pre-scans: real's
        # AnsibleCollectionConfig.default_collection is set while a
        # collection playbook loads and never restored afterwards, so a play
        # that loaded BEFORE such an import is still post-validated at RUN
        # time against whatever the LAST collection import left behind (see
        # CollectionDefaultScope#final).
        default_collection ||= begin
          entry_dir = File.dirname(expanded_path)
          CollectionDefaultScope.new(entry_dir, scan_final_default_collection(expanded_path, entry_dir))
        end

        # Every one of these is real's own DataLoader refusal for a file a
        # playbook load reaches: a vault blob with no secret prints the
        # [ERROR] + Origin block at rc=1, an unreadable file (a directory)
        # the read-error line at rc=4.
        content = begin
          Vault.maybe_decrypt(File.read(path))
        rescue Vault::NoSecretsError
          raise VaultFileError.new(path, "Attempting to decrypt but no vault secrets found.")
        rescue Vault::Error
          raise VaultFileError.new(path, "Decryption failed (no vault secrets were found that could decrypt).")
        rescue ex : IO::Error
          raise ImportedPlaybookUnreadableError.new(path, ex)
        end
        parse_string(content, path, default_become, default_become_user,
          import_chain + [expanded_path], default_collection)
      end
    end

    # The task-level source position lookup path for a task at `index`
    # under a section prefix ("0/tasks" for a play's tasks:, "" for a
    # bare task-file list).
    private def self.task_source_prefix(source_prefix : String, index : Int32) : String
      source_prefix.empty? ? index.to_s : "#{source_prefix}/#{index}"
    end

    # Stamps a parsed task with its source file and the YAML position of
    # its own mapping (see YamlSourceMap). Best-effort: without a map or
    # a matching path the task keeps line/col 0 and origin-labeled error
    # output is suppressed for it.
    private def self.stamp_task_source(task : Task, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : Nil
      task.source_file = source_file
      return unless source_map

      if pos = source_map.at?(task_source_prefix(source_prefix, index))
        task.source_line, task.source_col = pos
      end
      # ansible's load_list_of_tasks get_vars's an include_tasks:/
      # import_role: statement while loading it, so its vars warn before
      # the play starts even if the statement is never reached (issue
      # #1594). Only include_role: waits for execution.
      load_time_warning = task.include_tasks? || (task.include_role? && task.is_static_import?)
      warn_reserved_vars(task.vars.keys, task.source_file, task.source_line,
        load_time_warning ? nil : task, immediate: load_time_warning)
      warn_reserved_register(task.register, task.source_file, task.source_line, task)

      # The task's own `vars:` entries' defining positions - real points a
      # name-template error inside one at its `vars:` value (live-verified
      # 2.19.11: a role task's `vars: {tv: "{{ undef_tv }}"}` reports the
      # tv value's own line/column in the task's file).
      unless task.vars.empty?
        task.vars.each_key do |key|
          next unless source_file
          next unless (pos = source_map.at?("#{task_source_prefix(source_prefix, index)}/vars/#{key}"))
          task.vars_origins[key] = FileVarOrigin.new(File.expand_path(source_file), pos[0], pos[1])
        end
      end
    end

    # Parse playbook from string
    def self.parse_string(content : String, path : String = "playbook.yml", default_become : Bool = false, default_become_user : String? = nil,
                          import_chain : Array(String) = [] of String,
                          default_collection : CollectionDefaultScope? = nil) : Playbook
      collecting_reserved_warnings do
        # A string parse has no file to pre-scan, so a caller that does not
        # thread a scope in gets one with no final collection: real's
        # pending-play leak only exists for a playbook actually loaded from
        # disk.
        default_collection ||= CollectionDefaultScope.new(File.dirname(File.expand_path(path)))
        parse_string_uncollected(content, path, default_become, default_become_user, import_chain, default_collection)
      end
    end

    private def self.parse_string_uncollected(content : String, path : String = "playbook.yml", default_become : Bool = false, default_become_user : String? = nil,
                                              import_chain : Array(String) = [] of String,
                                              default_collection : CollectionDefaultScope? = nil) : Playbook
      playbook = Playbook.new(path)

      begin
        UnsafeValues.mark_yaml_text(content, path)
        yaml = YAML.parse(content)
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(path, content, ex)
      end

      # real's loader returns None for an empty (or comment-only) file and
      # Playbook._load_playbook_data refuses that as "Empty playbook,
      # nothing to do: <path>" (rc=4) - not the non-list NoneType message
      # (live-verified vs 2.21.6, top-level and imported alike).
      raise EmptyPlaybookError.new(path) if yaml.raw.nil?

      # libyaml accepts what Ansible refuses: a file whose unquoted
      # template parses as a collection used as a mapping key. The check
      # sits AFTER the parse so a genuine syntax error keeps its own
      # libyaml-derived report.
      check_template_quoting(path, content)

      # Playbook is an array of plays. A non-list document (a bare
      # string, a mapping) is Ansible's own playbook-load refusal -
      # "[ERROR]: A playbook must be a list of plays, got a <class '...'>
      # instead: <path>" with the document's Origin at 1:1, rc=4
      # (live-verified vs 2.19.11: a mapping document renders
      # _AnsibleTaggedDict and shows the file's first source line).
      unless yaml.as_a?
        type_name = datatag_type_name(yaml.raw)
        message = "A playbook must be a list of plays, got a <class '#{type_name}'> instead: #{path}"
        render = String.build do |io|
          io << "[ERROR]: " << message << "\n"
          if File.file?(path)
            io << "Origin: " << File.expand_path(path) << ":1:1\n"
            io << "\n"
            first_line = File.read_lines(path).first?.try(&.chomp) rescue nil
            if first_line && !first_line.empty?
              io << "1 " << first_line << "\n"
              io << "  ^ column 1\n"
            end
            io << "\n"
          end
        end
        raise PlaybookNotListError.new(message, render)
      end

      playbook_dir = File.dirname(path)

      # ansible-core 2.19 (constructor.py construct_mapping) warns on
      # duplicate mapping keys at LOAD time, before any play output, and
      # DataLoader caches the parse, so each file is warned on exactly
      # once per load - the scan here is hoisted out of the per-play loop
      # below so a multi-play playbook can't re-warn per play.
      source_map = YamlSourceMap.scan(content)
      warn_duplicate_map_keys(path, source_map)

      yaml.as_a.each_with_index do |play_yaml, index|
        if import_spelling = import_playbook_spelling(play_yaml)
          import_entry = play_yaml.as_h || raise "BUG: import entry is not a mapping"
          # Real builds the entry as a PlaybookInclude before touching the
          # imported file: _validate_attributes refuses a key the class
          # does not declare (`hosts:` on an import line), then the vars:
          # field load refuses a non-mapping, then validate/post_validate
          # refuse a list/null/undefined value. The order matters - a bad
          # key wins over a bad value, and both win over opening the file.
          validate_import_playbook_attributes(import_entry, File.expand_path(path), source_map, index)
          # PlaybookInclude's own `vars:` field load refuses a non-mapping
          # value on the import_playbook: line itself at load time (rc=4,
          # live-verified vs 2.19.11: "Vars in a PlaybookInclude must be
          # specified as a dictionary.") - checked before the imported
          # file even parses, matching real's load order (issue #815).
          if (imp_pb_vars_raw = play_yaml["vars"]?) && !imp_pb_vars_raw.raw.nil? && imp_pb_vars_raw.as_h?.nil?
            raise_non_dict_vars("PlaybookInclude", File.expand_path(path), source_map, index.to_s)
          end
          import_path = render_import_playbook_target(import_entry, import_spelling, path, playbook_dir, source_map, index)
          # PlaybookInclude carries its own vars:/tags:/when: onto every
          # play the imported file contributes - see
          # apply_import_playbook_entry's own comment.
          entry_vars = yaml_vars_hash(play_yaml["vars"]?)
          entry_tags = play_yaml["tags"]?.try { |tags_yaml| flatten_tag_list(tags_yaml) } || [] of String
          unless entry_tags.empty?
            warn_reserved_tagnames(play_yaml["tags"], path, source_map, "#{index}/tags")
          end
          entry_when = play_yaml["when"]?.try { |v| optional_condition_to_string(v) }
          entry_when_list = play_yaml["when"]?.try { |v| condition_to_list(v) }
          begin
            resolved_import_path = resolve_import_playbook_path(import_path, playbook_dir, default_collection.try(&.entry_dir))
            # PlaybookInclude sets AnsibleCollectionConfig.default_collection
            # when the file it loaded is a collection playbook (by FQCN, or
            # by living inside a collection tree real's loader sees), and
            # never restores it - every play parsed from here on, in ANY
            # file of this load, resolves its bare module names against that
            # collection first (issue #2816).
            if default_collection
              if collection = import_playbook_collection_name(import_path, resolved_import_path,
                   playbook_dir, default_collection.entry_dir)
                default_collection.name = collection
              end
            end
            imported = parse(resolved_import_path, default_become, default_become_user, import_chain, default_collection)
            apply_import_playbook_entry(imported, entry_vars, entry_tags, entry_when, entry_when_list,
              path, source_map, index)
            playbook.plays.concat(imported.plays)
          rescue ex : TypedRefusal
            raise ex
          rescue ex : TypeCastError
            raise ex
          rescue ex
            puts "Warning: Failed to import playbook '#{import_path}': #{ex.message}".colorize(:yellow)
          end
          next
        end

        begin
          play = parse_play(play_yaml, index, playbook_dir, File.expand_path(path), source_map, default_become, default_become_user, default_collection)
          playbook.plays << play
        rescue ex : TypedRefusal
          raise ex
        rescue ex : TypeCastError
          raise ex
        rescue ex
          puts "Warning: Failed to parse play #{index + 1}: #{ex.message}".colorize(:yellow)
        end
      end

      if playbook.plays.empty?
        raise "No valid plays found in playbook"
      end

      playbook
    end

    # import_playbook: only at playbook top level, FQCN spellings included (verified
    # vs 2.21.6). Key PRESENCE decides (null value is still an import entry).
    private def self.import_playbook_spelling(yaml : YAML::Any) : String?
      hash = yaml.as_h? || return nil
      present = [] of String
      hash.each_key do |key|
        key_str = key.to_s
        present << key_str if Task::IMPORT_PLAYBOOK_SPELLINGS.includes?(key_str)
      end
      return nil if present.empty?
      if present.size > 1
        # PlaybookInclude.preprocess_data's `len(keys) != 1` refusal is a
        # plain AnsibleError (rc=1, no Origin) whose message joins the
        # spellings SORTED, so the FQCNs always read before the bare one
        # whatever order the entry wrote them in.
        message = "Found conflicting import_playbook actions: #{present.sort.join(", ")}"
        raise ImportPlaybookEntryError.new(message, "[ERROR]: #{message}\n", 1)
      end
      present.first
    end

    # PlaybookInclude's FieldAttribute set (real's Base + Conditional +
    # Taggable plus the field itself). Base._validate_attributes walks the
    # entry in source order and refuses the first key that is not here
    # with "'<key>' is not a valid attribute for a PlaybookInclude",
    # parser-error rc=4 and the Origin at the KEY - so `hosts:` beside an
    # import line is refused exactly like a bad key on a Play (issue
    # #2778, live-verified vs 2.21.6). The import spelling itself is
    # skipped rather than listed: preprocess_data renames whichever
    # spelling was present to the bare field before validation runs, so
    # real never sees the FQCN key here.
    PLAYBOOK_INCLUDE_ATTRIBUTES = Set{
      "any_errors_fatal", "become", "become_exe", "become_flags",
      "become_method", "become_user", "check_mode", "connection",
      "debugger", "diff", "environment", "ignore_errors",
      "ignore_unreachable", "import_playbook", "module_defaults", "name",
      "no_log", "port", "remote_user", "run_once", "tags", "throttle",
      "timeout", "vars", "when",
    }

    private def self.validate_import_playbook_attributes(entry : Hash(YAML::Any, YAML::Any),
                                                         source_file : String?,
                                                         source_map : YamlSourceMap?,
                                                         index : Int32) : Nil
      entry.each_key do |key|
        key_str = key.to_s
        next if Task::IMPORT_PLAYBOOK_SPELLINGS.includes?(key_str)
        next if PLAYBOOK_INCLUDE_ATTRIBUTES.includes?(key_str)
        message = "'#{key_str}' is not a valid attribute for a PlaybookInclude"
        render = origin_error_render_at(message, source_file, source_map,
          import_playbook_key_origin(source_file, source_map, index, key_str))
        raise ImportPlaybookEntryError.new(message, render)
      end
    end

    # The Origin of a PlaybookInclude key refusal points at the key itself
    # (`hosts:` at 2:3), not at its value - the same walk-back from the
    # value node the play-level attribute validation does.

    # The KEY token's position for a source-map position that records the
    # value's start: walk back on the same source line to `key:`.
    private def self.key_origin_pos(source_file : String?, pos : YamlSourceMap::Pos?, key : String) : YamlSourceMap::Pos?
      return pos unless pos && source_file && File.file?(source_file)
      line = pos[0]
      return pos unless line > 0
      src_line = File.read_lines(source_file)[line - 1]?
      key_idx = src_line.try(&.index("#{key}:"))
      (key_idx && key_idx > 0) ? {line, key_idx + 1} : pos
    end

    private def self.import_playbook_key_origin(source_file : String?, source_map : YamlSourceMap?,
                                                index : Int32, key : String) : YamlSourceMap::Pos?
      return nil unless source_map
      pos = source_map.at?("#{task_source_prefix("", index)}/#{key}") || return nil
      key_origin_pos(source_file, pos, key)
    end

    # The import_playbook: target after real's two load steps: templated with entry
    # vars + extra vars + playbook_dir (undefined refuses rc=4 at the value), then
    # isa='string' coerces scalars (import_playbook: 42 opens <dir>/42).
    private def self.render_import_playbook_target(entry : Hash(YAML::Any, YAML::Any), spelling : String,
                                                   source_file : String, playbook_dir : String,
                                                   source_map : YamlSourceMap?, index : Int32) : String
      raw = entry[spelling]
      value_pos = source_map.try(&.at?("#{task_source_prefix("", index)}/#{spelling}"))
      if raw.raw.nil?
        message = "The field 'import_playbook' is required but was not set."
        render = origin_error_render_at(message, source_file, source_map,
          source_map.try(&.at?(task_source_prefix("", index))))
        raise ImportPlaybookEntryError.new(message, render)
      end
      if raw.as_a? || raw.as_h?
        message = "The field 'import_playbook' is supposed to be a string type, however the " \
                  "incoming data structure is a <class '#{datatag_type_name(raw.raw)}'>"
        raise ImportPlaybookEntryError.new(message,
          origin_error_render_at(message, source_file, source_map, value_pos))
      end
      text = raw.as_s? || return python_text(raw)
      # PlaybookInclude's own vars sit at the LOWEST precedence of the
      # context real templates with (`all_vars = self.vars.copy(); all_vars
      # |= variable_manager.get_vars()`), so playbook_dir overwrites an
      # entry var of that name and -e overwrites either.
      vars = yaml_vars_hash(entry["vars"]?)
      vars["playbook_dir"] = JSON::Any.new(File.expand_path(playbook_dir))
      RunOptions.extra_vars.each { |key, value| vars[key] = value }
      begin
        VarSubstitutor.new(vars: vars).substitute(text, strict: true)
      rescue ex : UndefinedVariableError
        message = KeywordMessage.bare("import_playbook", ex.message)
        raise ImportPlaybookEntryError.new(message,
          origin_error_render_at(message, source_file, source_map, value_pos))
      end
    end

    # to_text of a non-string YAML scalar, the conversion real's isa
    # 'string' validation applies to an import_playbook value.
    private def self.python_text(raw : YAML::Any) : String
      case value = raw.raw
      when Bool then python_bool_text(value)
      when Nil  then ""
      else           value.to_s
      end
    end

    # AnsibleCollectionConfig.default_collection for one load (issue #2816): real
    # sets it on collection imports and never restores it - `name` is the latest,
    # `final` (the load's LAST collection) is pre-scanned for run-time post-validation.
    # Python's str() spelling of a bool ("True"/"False"), shared by every
    # parser site that renders a YAML bool as Python text.
    private def self.python_bool_text(value : Bool) : String
      value ? "True" : "False"
    end

    # SourceContext.from_value for a value that carries no Origin tag:
    # real prints "Origin: <unknown>" plus the value's repr.
    private def self.unknown_origin_excerpt(text : String) : String
      "Origin: <unknown>\n\n#{text}"
    end

    # SourceContext.from_value for an untagged bool: the loader's bool
    # singletons carry no Origin tag, so real prints "Origin: <unknown>"
    # plus the value's Python repr.
    private def self.unknown_bool_origin(value : Bool) : String
      unknown_origin_excerpt(python_bool_text(value))
    end

    class CollectionDefaultScope
      property name : String?
      getter final : String?
      # The entry playbook's directory: its `collections/ansible_collections`
      # tree is the one real's loader treats as play-adjacent input.
      getter entry_dir : String

      def initialize(@entry_dir : String, @final : String? = nil)
        @name = nil
      end
    end

    # The final default_collection after the whole load rooted at *path* (import
    # structure only; best-effort - unreadable/templated targets stop the scan).
    # when:false imports still count (real forwards, never evaluates, them).
    private def self.scan_final_default_collection(path : String, entry_dir : String,
                                                   seen : Set(String) = Set(String).new) : String?
      expanded = File.expand_path(path)
      return nil if seen.includes?(expanded) || seen.size > 128
      seen << expanded
      content = begin
        File.read(path)
      rescue
        return nil
      end
      yaml = begin
        YAML.parse(content)
      rescue
        return nil
      end
      entries = yaml.as_a? || return nil
      playbook_dir = File.dirname(expanded)
      current = nil
      entries.each do |entry|
        spelling = begin
          import_playbook_spelling(entry)
        rescue
          nil
        end
        next unless spelling
        target = entry.as_h?.try(&.[spelling]?).try(&.as_s?)
        next unless target
        next if target.includes?("{{") || target.empty?
        resolved = resolve_import_playbook_path(target, playbook_dir, entry_dir)
        if collection = import_playbook_collection_name(target, resolved, playbook_dir, entry_dir)
          current = collection
        end
        if nested = scan_final_default_collection(resolved, entry_dir, seen)
          current = nested
        end
      end
      current
    end

    # The `namespace.collection` an import_playbook: target loads a play
    # from, or nil for a plain playbook. Two shapes set real's
    # default_collection:
    #  * the FQCN form _get_collection_playbook_path resolved into the
    #    playbook-adjacent tree,
    #  * any resolved path that lives inside the ENTRY playbook's
    #    `collections/ansible_collections` tree - real's
    #    _get_collection_name_from_path accepts both a relative import
    #    pointing there and the FQCN form, verified against 2.21.6.
    private def self.import_playbook_collection_name(target : String, resolved_path : String,
                                                     playbook_dir : String, entry_dir : String) : String?
      if collection_path = import_playbook_collection_path(target, playbook_dir)
        if File.expand_path(collection_path) == File.expand_path(resolved_path)
          segments = target.split('.')
          package = if segments.size >= 4 && (target.ends_with?(".yml") || target.ends_with?(".yaml"))
                      segments[0...-2]
                    else
                      segments[0...-1]
                    end
          return "#{package[0]}.#{package[1]}" if package.size >= 2
        end
      end
      collection_name_under_entry_tree(resolved_path, entry_dir)
    end

    # `ns.coll` for a file below `<entry playbook dir>/collections/
    # ansible_collections/<ns>/<coll>/`, nil anywhere else.
    private def self.collection_name_under_entry_tree(path : String, entry_dir : String) : String?
      root = collections_tree_root(File.expand_path(entry_dir))
      expanded = File.expand_path(path)
      return nil unless expanded.starts_with?("#{root}#{File::SEPARATOR}")
      segments = expanded[(root.size + 1)..].split(File::SEPARATOR)
      return nil if segments.size < 3
      "#{segments[0]}.#{segments[1]}"
    end

    # The file real resolves an import_playbook: target to: collection FQCN FIRST
    # (entry playbook's adjacent tree), then relative to the importing file
    # (verified vs 2.21.6).
    private def self.resolve_import_playbook_path(target : String, playbook_dir : String,
                                                  collection_root : String? = nil) : String
      if collection_root && !collection_root.empty? && collection_root != playbook_dir
        if collection_path = import_playbook_collection_path(target, collection_root)
          return collection_path
        end
      end
      if collection_path = import_playbook_collection_path(target, playbook_dir)
        return collection_path
      end
      File.expand_path(target, playbook_dir)
    end

    # _get_collection_playbook_path for the PLAYBOOK-ADJACENT collection
    # tree: `<collection>/playbooks/[<subdirs>/]<resource>[.yml|.yaml]`.
    # Deliberately only that tree - it is play INPUT that travels with the
    # playbook (see CollectionIndex's own note), while the controller's
    # installed collections are not name-resolution input for this engine
    # (KNOWN_MISSING.md). An FQCN reference is `ns.coll.resource` with any
    # further segments treated as subdirectories, and a trailing .yml/
    # .yaml belongs to the resource (AnsibleCollectionRef.from_fqcr's
    # playbook split). An unresolvable reference returns nil and the caller
    # falls back to the literal path, as real does.
    private def self.import_playbook_collection_path(name : String, playbook_dir : String) : String?
      return nil unless name.matches?(/\A\w+(\.\w+){2,}\z/)
      segments = name.split('.')
      return nil unless segments[0].matches?(/\A[\p{L}_][\p{L}\p{N}_]*\z/) &&
                        segments[1].matches?(/\A[\p{L}_][\p{L}\p{N}_]*\z/)
      if segments.size >= 4 && (name.ends_with?(".yml") || name.ends_with?(".yaml"))
        resource = "#{segments[-2]}.#{segments[-1]}"
        package = segments[0...-2]
      else
        resource = segments[-1]
        package = segments[0...-1]
      end
      base = File.join(collections_tree_root(playbook_dir),
        package[0], package[1], "playbooks")
      base = File.join([base] + package[2..]) unless package.size == 2
      direct = File.join(base, resource)
      return File.expand_path(direct) if File.exists?(direct)
      unless resource.ends_with?(".yml") || resource.ends_with?(".yaml")
        {".yml", ".yaml"}.each do |extension|
          candidate = "#{direct}#{extension}"
          return File.expand_path(candidate) if File.exists?(candidate)
        end
      end
      nil
    end

    # PlaybookInclude applies the import line's vars:, tags: and when: to
    # every play the imported file contributes (playbook_include.py's
    # load_data loop). Verified against ansible-core 2.21.6:
    #  * vars:  `entry.vars | new_obj.vars` - the import line's values WIN
    #    over the child play's own same-named vars: (and are visible while
    #    the child's templated `hosts:` is resolved);
    #  * tags:  unioned onto the play, which real's extend=True tag chain
    #    then inherits onto every task in it;
    #  * when:  PREPENDED to every imported top-level block and onto the
    #    implicit Gathering Facts task (Task#included_play_when).
    private def self.apply_import_playbook_entry(imported : Playbook,
                                                 entry_vars : Hash(String, JSON::Any),
                                                 entry_tags : Array(String),
                                                 entry_when : String?,
                                                 entry_when_list : Array(String)?,
                                                 importing_file : String,
                                                 source_map : YamlSourceMap,
                                                 entry_index : Int32) : Nil
      var_origins = Hash(String, {Int32, Int32}).new
      entry_vars.each_key do |key|
        next unless pos = source_map.at?("#{entry_index}/vars/#{key}")
        var_origins[key] = pos
      end
      parent_items = entry_when ? (entry_when_list || [entry_when]) : nil
      expanded_importer = File.expand_path(importing_file)
      imported.plays.each do |play|
        entry_vars.each do |key, value|
          play.vars[key] = value
          if pos = var_origins[key]?
            play.var_origins[key] = FileVarOrigin.new(expanded_importer, pos[0], pos[1])
          end
        end
        play.tags = (play.tags + entry_tags).uniq unless entry_tags.empty?
        if validation = play.tasks.find { |task| task.validate_argument_spec_play? }
          validation.tags = play.tags.empty? ? ["always"] : [] of String
        end
        render_imported_play_hosts(play, imported.path)
        next unless parent_items
        play.tasks.each do |task|
          own_when = task.when_condition
          own_items = task.when_condition_list || (own_when ? [own_when] : [] of String)
          task.when_condition = own_when ? "(#{entry_when}) and (#{own_when})" : entry_when
          task.when_condition_list = parent_items + own_items
          task.included_play_when = parent_items
        end
        # real does NOT prepend the import's when: to handlers (only
        # pre_tasks/roles/tasks/post_tasks), so the marker is recorded but
        # no condition is merged: it only lets the gather path see the
        # play's conditional when the play itself has no tasks.
        play.handlers.each { |handler| handler.included_play_when = parent_items }
      end
    end

    # real's Play.post_validate templates a play's `hosts:` before the
    # pattern is matched, so an imported play may name its target through
    # the import line's vars: (`hosts: "{{ target_hosts }}"` with
    # `vars: {target_hosts: web}` on the import_playbook: entry - verified
    # vs 2.21.6). krikri resolves hosts without templating, so do the one
    # case the import machinery is responsible for: render with the vars
    # the entry just contributed (plus play vars, vars_files and
    # extra-vars). A value still holding `{{ }}` is left for the old
    # unmatched-pattern path rather than guessed at.
    private def self.render_imported_play_hosts(play : Play, imported_path : String) : Nil
      vars = parse_time_vars(play, File.dirname(imported_path))
      RunOptions.extra_vars.each { |key, value| vars[key] = value }
      substitutor = VarSubstitutor.new(vars: vars)
      case hosts = play.hosts
      when String
        return unless hosts.includes?("{{")
        rendered = begin
          substitutor.substitute(hosts)
        rescue
          return
        end
        return if rendered.includes?("{{")
        play.hosts = rendered
        play.name = rendered if play.name == hosts
      when Array(String)
        rendered_items = hosts.map do |host|
          next host unless host.includes?("{{")
          begin
            rendered = substitutor.substitute(host)
            rendered.includes?("{{") ? host : rendered
          rescue
            host
          end
        end
        return if rendered_items == hosts
        play.hosts = rendered_items
        play.name = rendered_items.join(",") if play.name == hosts.join(",")
      end
    end

    # Parses a `module_defaults:` mapping into {module name => {arg =>
    # value}}. Keys are normalized to the bare module name, because
    # Ansible matches a short key against an FQCN task and vice versa -
    # verified against ansible-core 2.19.4: a `debug:` key supplies
    # defaults to an `ansible.builtin.debug:` task, and an
    # `ansible.builtin.debug:` key to a `debug:` task.
    #
    # An action-group key (`group/aws`) is expanded to its member
    # modules via ActionGroups, which reads the installed collections'
    # meta/runtime.yml exactly as Ansible does.
    def self.parse_module_defaults(yaml : YAML::Any?) : Hash(String, Hash(String, String))
      result = Hash(String, Hash(String, String)).new
      return result unless hash = yaml.try(&.as_h?)

      hash.each do |raw_key, raw_value|
        key = raw_key.to_s
        next unless args = raw_value.as_h?

        # An ACTION GROUP key stands for every module in that group.
        # Membership comes from the installed collections' own
        # meta/runtime.yml, the same source Ansible reads - see
        # ActionGroups. A group no installed collection defines resolves
        # to nothing, which is the honest outcome: there are no modules
        # for it to apply to.
        targets =
          if key.starts_with?("group/")
            members = ActionGroups.modules_for(key)
            # Ansible REFUSES the playbook for a group nothing
            # defines - "could not resolve the module_defaults group
            # <fq name>", exit 4 - rather than ignoring the key.
            unless members
              raise "Error loading module_defaults: could not resolve the module_defaults group #{ActionGroups.qualified_name(key)}"
            end
            members.map { |name| normalize_module_key(name) }
          else
            [normalize_module_key(key)]
          end

        targets.each do |target|
          entry = result[target] ||= Hash(String, String).new
          args.each { |arg, value| entry[arg.to_s] = safe_yaml_to_string(value) }
        end
      end
      result
    end

    def self.normalize_module_key(name : String) : String
      name.includes?('.') ? name.split('.').last : name
    end

    # Fills missing args from in-scope module_defaults (nearest scope wins, task's
    # own args win). A nearer entry WHOLLY replaces the outer (real dict.update
    # semantics; live-verified vs 2.21.6, issue #2692) - never merged per key.
    def self.apply_module_defaults(tasks : Array(Task), inherited : Hash(String, Hash(String, String))) : Nil
      tasks.each do |task|
        effective = inherited
        unless task.module_defaults.empty?
          effective = inherited.dup
          task.module_defaults.each do |module_name, args|
            effective[module_name] = args
          end
        end
        task.effective_module_defaults = effective

        if task.block?
          apply_module_defaults(task.block_tasks || [] of Task, effective)
          apply_module_defaults(task.rescue_tasks || [] of Task, effective)
          apply_module_defaults(task.always_tasks || [] of Task, effective)
          next
        end

        next unless defaults = effective[normalize_module_key(task.module_name)]?
        defaults.each do |arg, value|
          task.params[arg] = value unless task.params.has_key?(arg)
        end
      end
    end

    private def self.parse_play(yaml : YAML::Any, index : Int32, playbook_dir : String, source_file : String? = nil, source_map : YamlSourceMap? = nil, default_become : Bool = false, default_become_user : String? = nil, default_collection : CollectionDefaultScope? = nil) : Play
      unless yaml.as_h?
        raise "Play must be a YAML mapping (hash)"
      end

      # Real validates the play's keys against Play.FieldAttributes before any
      # field is read, so the first unknown key in playbook order refuses
      # the whole run (issue #2694). Runs before the parse below so a bad
      # key can never be silently dropped.
      validate_play_attributes(yaml, source_file, source_map, index)
      validate_play_validate_argspec_type(yaml, source_file, source_map, index)

      # Same load-time keyword value checks as parse_task's, with the play's
      # own positions: collections first (Task.preprocess_data validates it
      # before any attribute walk), then _load_tags, then Base.validate's
      # isa='string' check (issue #2922).
      validate_collections_keyword(yaml.as_h, source_file, source_map, index.to_s)
      validate_tags_keyword(yaml.as_h, source_file, source_map, index.to_s)
      validate_name_keyword(yaml.as_h, source_file, source_map, index.to_s)

      # `name:` present but empty (nil) must behave like a MISSING name,
      # not raise - YAML::Any#[]? returns a value for a null-valued key,
      # so the plain as_s here raised "Cast from Nil to String failed"
      # (surfaced as a raw "Warning: Skipping task"; role
      # armov.zabbix_agent2_lit_trellis_custom's tasks/main.yml, issue #11).
      # Real (2.19.11) accepts a null name and displays the action.
      explicit_name = yaml["name"]?.try(&.as_s?)

      # Get hosts (required)
      hosts_yaml = yaml["hosts"]?
      unless hosts_yaml
        # Ansible's required-field refusal, not a per-play parse warning:
        # Play.post_validate raises at load time and the whole run stops
        # with the play mapping's Origin (issue #2781).
        message = "The field 'hosts' is required but was not set."
        raise PlayHostsRequiredError.new(message,
          origin_error_render_at(message, source_file, source_map,
            source_map.try(&.at?(index.to_s))))
      end

      hosts = if hosts_yaml.as_a?
                hosts_yaml.as_a.map(&.as_s)
              else
                hosts_yaml.as_s
              end

      # A nameless play displays as its `hosts:` value in Ansible
      # (`PLAY [all]`, `PLAY [web,db]` for a list) - not a generic
      # "Play N" placeholder, which ansible-playbook never shows.
      name = explicit_name || (hosts.is_a?(Array) ? hosts.join(",") : hosts)

      play = Play.new(name, hosts)
      # Stamp the play's own source position (start of its YAML mapping):
      # feeds the implicit Gathering Facts task's `task path:` line at -vv.
      play.source_file = source_file
      if pos = source_map.try(&.at?(index.to_s))
        play.source_line = pos[0]
        play.source_col = pos[1]
      end

      # Parse play-level settings
      # -b/--become and --become-user are Ansible's base defaults for the
      # become-family keywords (base.py: FieldAttribute(default=
      # cliargs_deferred_get('become'))), so a play, block or task that
      # writes its own value still wins - resolve_become's "written
      # value, else play, else command line" ladder. `become: false`
      # written on the play must therefore stay false; only an ABSENT
      # key falls through to the command line (same false-vs-nil trap
      # resolve_become exists to avoid).
      written_become = parse_become_value(yaml["become"]?)
      play.become = written_become.nil? ? default_become : written_become
      # A play-level become: is an inherited FieldAttribute, so real does
      # NOT post-validate it when the play starts: each task it reaches
      # fails the keyword conversion as it runs (issue #1497). Carrying
      # the unconvertible text as the play's ambient default lets every
      # task and handler that lacks its own become: pick it up while the
      # tasks parse, and its value token labels the chain's lower links.
      play.become_invalid = invalid_bool_keyword_text(yaml["become"]?)
      if play_hash = yaml.as_h?
        play.invalid_keywords = layer_invalid_keywords(play.invalid_keywords, play_hash) do |keyword|
          play_keyword_origin(source_file, source_map, index, keyword)
        end
      end
      play.become_expr = yaml.as_h?.try { |task_hash| become_expr(task_hash) }
      if play.become_invalid || play.become_expr
        if origin = play_keyword_origin(source_file, source_map, index, "become")
          play.record_keyword_origin("become", origin)
        end
      end
      play.become_user = yaml["become_user"]?.try(&.as_s) || default_become_user
      play.become_flags = yaml["become_flags"]?.try(&.as_s)
      play.become_method = yaml["become_method"]?.try(&.as_s)
      {"become_user", "become_flags", "become_method"}.each do |keyword|
        if origin = play_keyword_origin(source_file, source_map, index, keyword)
          play.become_keyword_origins[keyword] = origin
        end
      end
      gather_facts_yaml = yaml["gather_facts"]?
      gather_facts_parsed = parse_become_value(gather_facts_yaml)
      play.gather_facts = gather_facts_parsed.nil? ? true : gather_facts_parsed
      play.gather_facts_set = !gather_facts_yaml.nil?
      play.force_handlers = parse_become_value(yaml["force_handlers"]?) || false
      play.keyword_failure = PlayKeywords.failure(yaml.as_h, source_map, index.to_s)
      play.check_mode = parse_optional_bool_or_template(yaml["check_mode"]?)
      play.check_mode_expr = template_expression(yaml["check_mode"]?)
      play.diff_mode = parse_optional_bool_or_template(yaml["diff"]?)
      play.diff_mode_expr = template_expression(yaml["diff"]?)

      play.order = yaml["order"]?.try { |value| safe_yaml_to_string(value).strip }
      play.remote_user = yaml["remote_user"]?.try { |entry| safe_yaml_to_string(entry).strip }
      parsed_port = PortKeyword.parse(yaml["port"]?)
      play.port = parsed_port.number
      play.port_expr = parsed_port.expr
      play.port_invalid = parsed_port.invalid
      play.port_origin = keyword_value_origin_tuple(source_file, source_map, "", index, "port") if parsed_port.written?
      play.connection = yaml["connection"]?.try { |entry| safe_yaml_to_string(entry).strip }
      play.debugger = yaml["debugger"]?.try { |entry| safe_yaml_to_string(entry).strip }
      # Play-level ignore_unreachable: is inherited by every task and
      # handler that does not write its own, exactly like ignore_errors:
      # (ansible makes both inherited FieldAttributes). Read BEFORE the
      # tasks parse because the ambient value is consumed there.
      play.ignore_unreachable = parse_become_value(yaml["ignore_unreachable"]?) || false
      if written_no_log = yaml["no_log"]?
        play.no_log_scope = no_log_scope_for(written_no_log,
          keyword_value_origin_tuple(source_file, source_map, "", index, "no_log"))
      end
      play.task_timeout, play.task_timeout_expr = parse_timeout_value(yaml["timeout"]?)
      play.task_timeout_invalid = invalid_int_keyword_repr(yaml["timeout"]?)
      play.task_timeout_origin = keyword_value_origin_tuple(source_file, source_map, "", index, "timeout")
      play.throttle_value = sourced_throttle_value(yaml["throttle"]?, source_file, source_map, "", index)

      # environment: at play scope - the env-var dict every task in the
      # play inherits (live-verified vs 2.19.11: a play-level
      # `environment: {PATH: ...}` applies to every task, so a bare
      # `command:` with argv finds its binary on the given PATH). A
      # task's or block's own environment: wins per variable.
      if play_env = parse_environment_value(yaml["environment"]?)
        play.environment_layers = [play_env]
        play.environment_layer_origins = [environment_entry_origins(yaml["environment"]?, source_file, source_map, index.to_s)]
      end

      # vars_prompt: each entry is a mapping with at least a name; the
      # rest (prompt, private, default) are optional.
      if prompts = yaml["vars_prompt"]?.try(&.as_a?)
        prompts.each do |entry|
          next unless fields = entry.as_h?
          parsed = Hash(String, String).new
          fields.each { |key, field_value| parsed[key.to_s] = safe_yaml_to_string(field_value) }
          play.vars_prompt << parsed if parsed.has_key?("name")
        end
      end
      # An unset `strategy:` falls back to ANSIBLE_STRATEGY, ansible-core's
      # DEFAULT_STRATEGY setting; the play keyword always wins over it
      # (verified against ansible-core 2.21.6: `strategy: linear` still
      # runs linearly with ANSIBLE_STRATEGY=free). krikri has no
      # ansible.cfg parser, so the env var is the only source of that
      # default. An empty value stays unset: ansible's own loader dies on
      # one with an internal "non-empty plugin name is required" traceback,
      # which is not behavior worth reproducing.
      play.strategy = yaml["strategy"]?.try { |value| safe_yaml_to_string(value).strip } ||
                      ENV["ANSIBLE_STRATEGY"]?.presence
      if subset_yaml = yaml["gather_subset"]?
        # An empty token is KEPT, not dropped: real forwards the play
        # keyword into the fact module's argument spec unchanged, so
        # `gather_subset: ""` (or [""]) reaches get_collector_names as the
        # empty token and fails the implicit gather with `Bad subset ''`
        # (issue #2897). A literal `[]` stays the empty sequence, which
        # Ansible treats as its "all" default.
        play.gather_subset =
          if list = subset_yaml.as_a?
            list.map { |token| safe_yaml_to_string(token).strip }
          else
            safe_yaml_to_string(subset_yaml).split(',', remove_empty: false).map(&.strip)
          end
      end
      if timeout_yaml = yaml["gather_timeout"]?
        play.gather_timeout = safe_yaml_to_string(timeout_yaml).strip.to_i64?
      end
      if fact_path_yaml = yaml["fact_path"]?
        path = safe_yaml_to_string(fact_path_yaml).strip
        play.fact_path = path unless path.empty?
      end
      # Unresolvable strategy: real REFUSES (rc=1, verified vs 2.19.4) rather than
      # falling back - third-party plugins included (#1439/#1657). StrategyRetryFallback
      # env is the opt-in to the linear stand-in (#1542), printing real's pair verbatim.
      if strategy = play.strategy
        unless strategy.empty? || VALID_STRATEGIES.includes?(strategy)
          if source = strategy_plugin_source(strategy, playbook_dir)
            if Krikri::StrategyRetryFallback.settings
              warn_third_party_strategy_deprecation
              play.ignored_strategy_plugin = true
            else
              raise UnexecutableStrategyPluginError.new(strategy, source)
            end
          else
            # Real prints a PLAY banner to stdout first, then this
            # [ERROR] line with the play's Origin block to stderr (see
            # fail_invalid_strategy in krikri-playbook.cr), so the refusal
            # is deferred to the play's start instead of raised here at
            # load; the block is built here where the source map lives,
            # at the play mapping real wraps (issue #3484).
            message = "Invalid play strategy specified: #{strategy}"
            render = origin_error_render_at(message, source_file, source_map,
              source_map.try(&.at?(index.to_s)))
            play.invalid_strategy_render = render
          end
        end
      end
      play.module_defaults = parse_module_defaults(yaml["module_defaults"]?)
      play.any_errors_fatal = parse_become_value(yaml["any_errors_fatal"]?) || false
      if mfp = yaml["max_fail_percentage"]?
        play.max_fail_percentage = PlayKeywords.percent_value(mfp)
      end

      # collections: string/list resolved through by this play's bare names.
      # default_collection is prepended to every play (issue #2816); a no-list play
      # loaded before any collection import picks up the load's final one at run time.
      current_default = default_collection.try(&.name)
      if collections_yaml = yaml["collections"]?
        if list = collections_yaml.as_a?
          play.collections = list.compact_map(&.as_s?)
        elsif s = collections_yaml.as_s?
          play.collections = [s]
        end
        if (collection = current_default) && !play.collections.includes?(collection)
          play.collections.unshift(collection)
        end
      elsif collection = current_default || default_collection.try(&.final)
        play.collections = [collection]
      end
      # Task parsing below resolves bare module names against this play's
      # collection list, and needs the entry playbook's adjacent collection
      # tree to find a collection's own module files (a collection
      # playbook's own directory has no `collections/` below it).
      play.collection_root_dir = default_collection.try(&.entry_dir)
      play.default_collection = current_default

      # vars_files: a list whose entries are either a path or a nested
      # list of candidate paths (first existing one wins).
      if vars_files_yaml = yaml["vars_files"]?.try(&.as_a?)
        vars_files_yaml.each do |entry|
          if alternatives = entry.as_a?
            play.vars_files << alternatives.map { |alt| safe_yaml_to_string(alt) }
          else
            play.vars_files << [safe_yaml_to_string(entry)]
          end
        end
        # ansible-core loads a play's vars_files while finalizing the play,
        # before any play output - a reserved top-level name in such a file
        # warns (Origin block and all) on stderr BEFORE the PLAY banner. A
        # templated path is only resolvable per host at runtime, so only
        # literal candidates are checked here; the runtime loader in
        # TaskExecutor#load_vars_files covers those too, and the per
        # file+key dedup set turns the overlap into a no-op rather than a
        # double warning.
        play.vars_files.each do |candidates|
          candidates.each do |candidate|
            next if candidate.includes?("{{")
            path = vars_files_candidate_paths(candidate, playbook_dir).find { |candidate_path| File.file?(candidate_path) }
            next unless path
            warn_reserved_toplevel_vars_file(path)
            break
          end
        end
      end

      # serial: accepts a scalar (`serial: 2`, `serial: "50%"`) or a list
      # of them (`serial: [1, 2]`), where each entry sizes one batch and
      # the LAST entry sizes every remaining batch.
      if serial_yaml = yaml["serial"]?
        entries = serial_yaml.as_a? || [serial_yaml]
        play.serial = entries.map { |entry| serial_batch_token(entry) }
        play.serial = play.serial.map(&.strip).reject(&.empty?)
      end

      # Parse play-level vars
      # A non-mapping play `vars:` is ansible-core's own playbook-load
      # refusal - Base._load_vars with the Play class name, rc=4, before
      # any play banner (issue #815).
      if (play_vars_raw = yaml["vars"]?) && !play_vars_raw.raw.nil? && play_vars_raw.as_h?.nil?
        raise_non_dict_vars("Play", source_file, source_map, index.to_s)
      end
      if vars_yaml = yaml["vars"]?.try(&.as_h?)
        vars_yaml.each do |key, value|
          play.vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true))
          if source_map && source_file && (pos = source_map.at?("#{index}/vars/#{key}"))
            play.var_origins[key.to_s] = FileVarOrigin.new(File.expand_path(source_file), pos[0], pos[1])
          end
        end
        warn_reserved_vars(vars_yaml.keys.map(&.to_s), source_file, play_start_line(source_map, index))
      end

      # Only now that the play's vars have been parsed can a templated
      # vars_files path be resolved (ansible finalizes vars_files with
      # those vars available). A path still holding `{{ }}` here depends
      # on facts, so TaskExecutor's runtime loader has to check it.
      check_play_vars_files(play, playbook_dir)

      # The map stays on the play: the roles: entries' invocation vars are
      # labeled from it by RoleLoader.load_roles.
      play.source_map = source_map

      # A scalar `tags: never` on the play itself is as valid as the list
      # form (real Ansible treats any task keyword list-or-scalar here).
      if tags_yaml = yaml["tags"]?
        play.tags = flatten_tag_list(tags_yaml)
        warn_reserved_tagnames(tags_yaml, source_file, source_map, "#{index}/tags")
      end

      # Execution order pre_tasks, roles:, tasks:, post_tasks: (pre_tasks was
      # entirely unparsed - geerlingguy molecule converge shape). Handler flush
      # timing across sections is not modeled separately; sequencing is exact.
      pre_tasks = [] of Task
      # What a static import_tasks: inside this play may template its file
      # path against: real's VariableManager.get_vars(play=play,
      # task=task) at load time - play vars/vars_files and extra-vars.
      # Built before the first section so pre_tasks: gets it too.
      pre_parse_vars = parse_time_vars(play, playbook_dir)
      if pre_tasks_yaml = yaml["pre_tasks"]?.try(&.as_a?)
        pre_tasks = parse_tasks(pre_tasks_yaml, play, "pre_task in play '#{name}'", file_dir: playbook_dir, known_vars: pre_parse_vars, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: "#{index}/pre_tasks")
      end

      # Parse roles: - their tasks/handlers run BEFORE the play's own
      # tasks:/handlers:, after any pre_tasks: (matching Ansible).
      role_tasks = [] of Task
      role_handlers = [] of Task
      if roles_yaml = yaml["roles"]?.try(&.as_a?)
        begin
          role_tasks, role_handlers = RoleLoader.load_roles(roles_yaml, play, playbook_dir, source_map, "#{index}/roles")
        rescue ex : RoleNotFoundError
          # Ansible's Origin for this raise points at the offending roles:
          # ENTRY itself (live-verified vs 2.19.11: `- zzznope` reports
          # column 5, the value's own position). The loader raise has no
          # source context, so locate the first entry this play names
          # that really doesn't resolve and attach the block here;
          # without one, the message-only render is used.
          unless ex.render
            entry_index = roles_yaml.index do |entry|
              next false unless entry_name = entry.as_s? || entry.as_h?.try(&.["name"]?.try(&.as_s?))
              !RoleLoader.role_exists?(entry_name, playbook_dir, play.collections, play.default_collection)
            end
            if entry_index
              ex.render = origin_error_render(
                ex.message || "role not found", source_file, source_map, "#{index}/roles/#{entry_index}")
            end
          end
          raise ex
        end
      end

      # Parse tasks. Rebuild the load-time var view now that the roles:
      # section has contributed its defaults/exports - real's Play.load_data
      # loads roles before tasks, so their defaults are already in
      # get_vars for these imports.
      parse_vars = parse_time_vars(play, playbook_dir)
      own_tasks = [] of Task
      if tasks_yaml = yaml["tasks"]?.try(&.as_a?)
        own_tasks = parse_tasks(tasks_yaml, play, "task in play '#{name}'", file_dir: playbook_dir, known_vars: parse_vars, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: "#{index}/tasks")
      end

      post_tasks = [] of Task
      post_parse_vars = parse_time_vars(play, playbook_dir)
      if post_tasks_yaml = yaml["post_tasks"]?.try(&.as_a?)
        post_tasks = parse_tasks(post_tasks_yaml, play, "post_task in play '#{name}'", file_dir: playbook_dir, known_vars: post_parse_vars, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: "#{index}/post_tasks")
      end

      validation_task = build_play_validate_argspec_task(play, yaml["validate_argspec"]?, explicit_name, source_file, source_map, index, playbook_dir)
      play.tasks = pre_tasks + role_tasks + own_tasks + post_tasks
      play.tasks.unshift(validation_task) if validation_task
      apply_module_defaults(play.tasks, play.module_defaults)
      apply_module_defaults(play.handlers, play.module_defaults)

      # A play-level run_once: is a field attribute inherited by every task
      # that does not write its own, and ansible post-validates it with
      # boolean() when that task runs: an unconvertible value fails the
      # first task that is not skipped, with the chain's lower links
      # Origin'd at the play's value token (live-verified vs 2.21.6, issue
      # #1444: `run_once: kpg-maybe` at play level fails the play's first
      # task, but a `when: false` first task is skipped and the next one
      # fails instead). A templated value is resolved by real per task;
      # until krikri does the same it keeps the pre-existing lenient parse.
      if run_once_yaml = yaml["run_once"]?
        if expr = template_expression(run_once_yaml)
          play.run_once_expr = expr
          apply_play_strategy_expr(play.tasks, "run_once", expr, play_keyword_origin(source_file, source_map, index, "run_once"))
        else
          apply_play_run_once(play.tasks,
            run_once_boolean_value(run_once_yaml),
            invalid_bool_keyword_text(run_once_yaml),
            play_keyword_origin(source_file, source_map, index, "run_once"))
        end
      end

      # Parse handlers
      own_handlers = [] of Task
      if handlers_yaml = yaml["handlers"]?.try(&.as_a?)
        own_handlers = parse_tasks(handlers_yaml, play, "handler", file_dir: playbook_dir, known_vars: parse_time_vars(play, playbook_dir), playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: "#{index}/handlers", handler: true)
      end
      # The play's own handlers: section is one handler block of its own,
      # loaded after every role's blocks - see Task#handler_block_id.
      play_handlers_block_id = (role_handlers.max_of?(&.handler_block_id) || 0) + 1
      own_handlers.each { |handler| handler.handler_block_id = play_handlers_block_id }
      play.handlers = role_handlers + own_handlers

      # A play-level any_errors_fatal: is inherited by every task AND
      # handler that does not write its own, and ansible post-validates it
      # with boolean() when each one runs: an unconvertible value fails
      # each task as it runs (a skipped task still skips first), with the
      # chain's lower links Origin'd at the play's value token
      # (live-verified vs 2.21.6, issue #1465). A templated value is
      # resolved by real per task; until krikri does the same it keeps the
      # pre-existing lenient parse.
      if any_errors_fatal_yaml = yaml["any_errors_fatal"]?
        if expr = template_expression(any_errors_fatal_yaml)
          play.any_errors_fatal_expr = expr
          origin = play_keyword_origin(source_file, source_map, index, "any_errors_fatal")
          apply_play_strategy_expr(play.tasks, "any_errors_fatal", expr, origin)
          apply_play_strategy_expr(play.handlers, "any_errors_fatal", expr, origin)
        else
          invalid = invalid_bool_keyword_text(any_errors_fatal_yaml)
          origin = play_keyword_origin(source_file, source_map, index, "any_errors_fatal")
          apply_play_any_errors_fatal(play.tasks, invalid, origin)
          apply_play_any_errors_fatal(play.handlers, invalid, origin)
        end
      end

      # Play-level ignore_errors: reaches every task and handler (ansible
      # prints `...ignoring` and carries on); a task's or block's own
      # ignore_errors: still wins.
      if play_ignore = yaml["ignore_errors"]?
        apply_play_ignore_errors(play.tasks, parse_ignore_errors(play_ignore), template_expression(play_ignore))
        apply_play_ignore_errors(play.handlers, parse_ignore_errors(play_ignore), template_expression(play_ignore))
      end

      # Every STATIC import_role: this play parsed (pre_tasks:, tasks:,
      # post_tasks:, a role's own files and their nested imports) joins
      # the play-wide defaults layer now, i.e. after the roles: entries
      # already published theirs - see Play#pending_static_role_scope.
      RoleLoader.flush_static_role_scope(play)

      play
    end

    # The block/rescue/always child lists every play-level apply walker
    # recurses through (issue #3285: four near-identical walkers).
    private def self.each_task_child_list(task : Task, &)
      [task.block_tasks, task.rescue_tasks, task.always_tasks].each do |children|
        children.try { |list| yield list }
      end
    end

    # Proc-typed (not yield) so the recursion is an ordinary call -
    # a yielding block would inline-expand forever.
    private def self.each_task_descendant_list(tasks : Array(Task), &visit : Proc(Task, Nil))
      tasks.each do |task|
        visit.call(task)
        each_task_child_list(task) { |list| each_task_descendant_list(list, &visit) }
      end
    end

    # Records *origin* under *keyword* in task.inherited_keyword_origins
    # (issue #3283: this map is the generic keyword-origin map, not
    # become's alone; in-place, no per-call dup - see
    # Task#record_keyword_origin).
    private def self.inherit_keyword_origin(task : Task, keyword : String, origin : {String, Int32, Int32}?) : Nil
      return unless origin
      task.record_keyword_origin(keyword, origin)
    end

    private def self.apply_play_ignore_errors(tasks : Array(Task), value : Bool, expr : String?) : Nil
      each_task_descendant_list(tasks) do |task|
        if task.ignore_errors_explicit?
          unless task.inherited_ignore_errors_set?
            task.inherited_ignore_errors = value
            task.inherited_ignore_errors_expr = expr
            task.inherited_ignore_errors_set = true
          end
          next
        end
        task.ignore_errors = value
        task.ignore_errors_expr = expr
      end
    end

    # Hands a play-level run_once: to every task that did not write its
    # own, blocks' children included (the keyword rides the field-attribute
    # chain block -> task). The play's value ORIGIN follows it along so the
    # keyword failure chain's lower links point at the play's value token
    # instead of the task: `keyword_value_origin` reads that map before
    # scanning the task's own file, and a role task's own file holds no
    # such line to find.
    private def self.apply_play_run_once(tasks : Array(Task), value : Bool, invalid : String?, origin : {String, Int32, Int32}?) : Nil
      each_task_descendant_list(tasks) do |task|
        next if task.run_once_explicit?
        task.run_once = value
        task.run_once_invalid = invalid
        inherit_keyword_origin(task, "run_once", origin)
      end
    end

    # Hands a play-level any_errors_fatal: to every task and handler that
    # did not write its own, blocks' children included. The play's value
    # ORIGIN follows it along for the same reason as apply_play_run_once:
    # the keyword failure chain's lower links belong at the play's value
    # token, and a role task's own file holds no such line to find.
    private def self.apply_play_any_errors_fatal(tasks : Array(Task), invalid : String?, origin : {String, Int32, Int32}?) : Nil
      return unless invalid
      each_task_descendant_list(tasks) do |task|
        next if task.any_errors_fatal_explicit?
        task.any_errors_fatal_invalid = invalid
        inherit_keyword_origin(task, "any_errors_fatal", origin)
      end
    end

    private def self.apply_play_strategy_expr(tasks : Array(Task), keyword : String, expr : String, origin : {String, Int32, Int32}?) : Nil
      each_task_descendant_list(tasks) do |task|
        if keyword == "run_once"
          next if task.run_once_explicit?
          task.run_once_expr = expr
        else
          next if task.any_errors_fatal_explicit?
          task.any_errors_fatal_expr = expr
        end
        inherit_keyword_origin(task, keyword, origin)
      end
    end

    # The boolean ansible's boolean() reads an already validated literal
    # run_once: value as (its own TRUE set, so `run_once: on` and
    # `run_once: 1` both mean once).
    private def self.run_once_boolean_value(yaml : YAML::Any) : Bool
      ansible_bool_value(yaml) || false
    end

    # A play-level keyword's VALUE token in the playbook source, as an
    # Origin tuple - what ansible labels the middle/lower links of a
    # keyword failure with when the value came from the play rather than
    # the failing task (see apply_play_run_once).
    private def self.play_keyword_origin(source_file : String?, source_map : YamlSourceMap?, index : Int32, keyword : String) : {String, Int32, Int32}?
      return nil unless source_file && source_map
      return nil unless pos = source_map.at?("#{index}/#{keyword}")
      {File.expand_path(source_file), pos[0], pos[1]}
    end

    # Parse task-shaped YAML nodes, skipping (with a warning) any entry
    # that fails, rather than failing the whole list. Shared by play tasks/
    # handlers, blocks, and (via RoleLoader) role task files. file_dir roots
    # import/include resolution; role_path/playbook_dir are library/ roots.
    def self.parse_tasks(tasks_yaml : Array(YAML::Any), play : Play, context : String, file_dir : String, known_vars : Hash(String, JSON::Any)? = nil, role_path : String? = nil, playbook_dir : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", handler : Bool = false) : Array(Task)
      collecting_reserved_warnings do
        parse_tasks_uncollected(tasks_yaml, play, context, file_dir, known_vars, role_path, playbook_dir, source_file, source_map, source_prefix, handler)
      end
    end

    private def self.parse_tasks_uncollected(tasks_yaml : Array(YAML::Any), play : Play, context : String, file_dir : String, known_vars : Hash(String, JSON::Any)? = nil, role_path : String? = nil, playbook_dir : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", handler : Bool = false) : Array(Task)
      # ansible-core's load_list_of_tasks asserts on any non-mapping entry
      # (null entries are dropped by load_list_of_blocks before reaching
      # it), and Block._load wraps that assertion into the malformed-block
      # parser error that refuses the whole run (rc=4). Every task-list
      # entry point - play sections, block children, role files and
      # runtime includes - comes through here, so check the whole list
      # once before per-task parsing turns it into a warning.
      if first_malformed_imported_list(YAML::Any.new(tasks_yaml))
        raise MalformedImportedTasksError.new(
          malformed_imported_tasks_render(source_file, YAML::Any.new(tasks_yaml), source_map, source_prefix))
      end

      tasks = [] of Task

      tasks_yaml.each_with_index do |task_yaml, index|
        # ansible-core's load_list_of_blocks silently DROPS a null list entry
        # (`- ` with nothing after it) - it never reaches load_list_of_tasks,
        # which would refuse a non-dict. dzangolab.gitlab_runner ends its
        # tasks/global-setup.yml with exactly that stray entry and real
        # ansible-playbook 2.21.6 runs the file's two tasks with no output
        # about it, while this engine degraded it to a raw "Warning:
        # Skipping task in imported <file> 3: Task must be a YAML mapping
        # (hash)" on stdout (issue #1417, live-verified). Anything else
        # non-mapping stays a parse failure exactly as before.
        next if task_yaml.raw.nil?
        begin
          raise_include_conflicting_action(task_yaml, source_file, source_map, source_prefix, index)
          if imported = try_parse_import_tasks(task_yaml, play, file_dir, known_vars, role_path, playbook_dir, source_file, source_map, source_prefix, index, handler)
            tasks.concat(imported)
          else
            task = parse_task(task_yaml, index, play, file_dir, known_vars, role_path, playbook_dir, source_file, source_map, source_prefix, handler)
            stamp_task_source(task, source_file, source_map, source_prefix, index)
            tasks << task
          end
        rescue ex : TypedRefusal
          raise ex
        rescue ex : TypeCastError
          raise ex
        rescue ex
          puts "Warning: Skipping #{context} #{index + 1}: #{ex.message}".colorize(:yellow)
        end
      end

      tasks
    end

    # import_tasks: resolves at PARSE time, splicing tasks into the caller;
    # its when:/tags: apply to each inlined task; loop: is refused (StaticImportLoopError).
    # Returns nil for non-import_tasks: nodes. (resolve_include_path below tries
    # file_dir first, then a leading tasks/ stripped - no tasks/tasks doubling.)
    def self.resolve_include_path(file_rel : String, file_dir : String, missing_dir : String? = nil) : String
      direct = File.expand_path(file_rel, file_dir)
      if File.exists?(direct)
        # path_dwim_relative's first candidate is a RAW os.path.join, unnormalised
        # (a literal ./ survives into the included: line; display-only). Absolute
        # sources keep expand_path. The raw join anchors at the role tasks/ top;
        # later candidates are normalised (#2335).
        unless file_rel.starts_with?("/")
          raw = File.join(role_task_tree_root(file_dir), file_rel)
          return raw if File.exists?(raw)
        end
        return direct
      end

      if file_rel.starts_with?("tasks/")
        stripped = File.expand_path(file_rel[6..], file_dir)
        return stripped if File.exists?(stripped)
      end

      # Role task files also search the ROLE ROOT (one above tasks/) - Ansible's
      # relative-include search does not stop at the including file's directory
      # (ansible-network.cisco_ios, round821: includes/ beside tasks/).
      if role_root = role_root_from_tasks_dir(file_dir)
        # Try the role's tasks/ (or handlers/) TREE ROOT, not just file_dir - Ansible
        # always searches it, however deeply nested the including file is. Raw join
        # first (preserves // in included: lines), normalised fallbacks after
        # (#3035, #3069).
        tree_root = role_task_tree_root(file_dir)
        if !file_rel.starts_with?("/")
          raw = File.join(tree_root, file_rel)
          return raw if File.exists?(raw)
        end

        tasks_root = File.join(role_root, "tasks")
        {tasks_root, role_root}.each do |root|
          expanded = File.expand_path(file_rel, root)
          return expanded if File.exists?(expanded)
        end
      end

      # Ansible's last candidate for a relative include is the PLAYBOOK
      # directory (loader.get_basedir() + source), in both role and
      # non-role contexts - not just for role files. So a playbook
      # subdirectory's include_tasks (`sub/a.yml` doing
      # `include_tasks: sub/b.yml`) resolves against the playbook dir
      # when the target isn't a sibling of the including file, and a
      # not-found include reports this same playbook-dir-joined path
      # (live-verified against ansible-core 2.20: the missing-file error
      # shows <playbook_dir>/sub/b.yml, not the doubled sub/sub/b.yml).
      return File.expand_path(file_rel, missing_dir) if missing_dir

      direct
    end

    # <role>/tasks(/…nested) -> <role>, or nil if file_dir isn't under a
    # "tasks" directory at all. "handlers" counts too - a handler's own
    # include_tasks: (`handlers/main.yml`'s `include_tasks: tasks/
    # restart_unbound.yml`, aruhier.ansible_role_unbound) resolves
    # against the ROLE's tasks/ tree in Ansible: its include search
    # from a role handler considers the role root and the role's tasks/
    # dir, and the role-relative "tasks/..." prefix then lands exactly
    # on <role>/tasks/restart_unbound.yml.
    private def self.role_root_from_tasks_dir(file_dir : String) : String?
      split = role_tree_parts(file_dir) || return nil
      parts, tasks_index = split
      parts[0...tasks_index].join(File::SEPARATOR)
    end

    # <role>/tasks(/…nested) -> <role>/tasks (the same for handlers), or
    # file_dir itself when it isn't inside a role's tasks/ tree at all.
    # Ansible's raw include candidate is os.path.join(role_path, dirname,
    # source), so the raw form of a nested file's include is anchored at
    # that top, not at the including file's own subdirectory.
    private def self.role_task_tree_root(file_dir : String) : String
      split = role_tree_parts(file_dir) || return file_dir
      parts, tasks_index = split
      parts[0..tasks_index].join(File::SEPARATOR)
    end

    private def self.role_tree_parts(file_dir : String) : {Array(String), Int32}?
      parts = file_dir.split(File::SEPARATOR)
      tasks_index = parts.rindex { |part| part == "tasks" || part == "handlers" }
      return nil unless tasks_index
      {parts, tasks_index}
    end

    private def self.try_parse_import_tasks(yaml : YAML::Any, play : Play, file_dir : String, known_vars : Hash(String, JSON::Any)? = nil, role_path : String? = nil, playbook_dir : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, handler : Bool = false) : Array(Task)?
      hash = yaml.as_h?
      return nil unless hash

      import_value = directive(hash, "import_tasks")
      return nil unless import_value

      # import_tasks: loads a TaskInclude (HandlerTaskInclude in a handler),
      # so Base._validate_attributes refuses `listen:` here before the file
      # is resolved - Origin at the key, with the suppression hint
      # (live-verified vs 2.21.6).
      validate_listen_attribute(hash, handler ? "HandlerTaskInclude" : "TaskInclude", source_file, source_map, source_prefix, source_index)

      # `static:` was removed by modern ansible-core; a TaskInclude carrying it
      # hard-fails the whole playbook rc=4 at load. Validated here so the blast
      # radius matches; the render covers both parse-time and runtime-include aborts.
      if hash["static"]?
        raise InvalidIncludeAttributeError.new("static", "TaskInclude",
          include_attribute_render("static", "TaskInclude", source_file, source_map, task_source_prefix(source_prefix, source_index)))
      end

      # The import_tasks: line's own `vars:` (inherited by every task the
      # import inlines) must be a mapping - TaskInclude's field load
      # refuses anything else at playbook-load time (HandlerTaskInclude's
      # own wording inside a handler, live-verified vs 2.19.11).
      if (import_vars_raw = hash["vars"]?) && !import_vars_raw.raw.nil? && import_vars_raw.as_h?.nil?
        raise_non_dict_vars(handler ? "HandlerTaskInclude" : "TaskInclude", source_file, source_map, task_source_prefix(source_prefix, source_index))
      end

      # load_list_of_tasks get_vars's the import_tasks: statement itself
      # (see warn_reserved_vars' immediate comment), so its own vars warn
      # here, before the check_options/file resolution below that real
      # reaches afterwards.
      if import_vars = hash["vars"]?.try(&.as_h?)
        import_line = 1
        if source_map && (pos = source_map.at?(task_source_prefix(source_prefix, source_index)))
          import_line = pos[0]
        end
        warn_reserved_vars(import_vars.keys.map(&.to_s), source_file, import_line, immediate: true)
      end

      # The statement's own tags: warning belongs to the import LINE, so
      # it prints before the imported file's tasks are parsed (real loads
      # the TaskInclude before expanding the import - live-verified vs
      # 2.21.6).
      if import_tags_yaml = hash["tags"]?
        warn_reserved_tagnames(import_tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/tags")
      end

      # ansible's Task.preprocess_data runs BEFORE TaskInclude.check_options:
      # a with_*: loop keyword with no value, or one that repeats a loop
      # the same statement already assigned, is a plain AnsibleError
      # (rc=1, Origin at the statement) rather than a parser error. Has to
      # be checked here, before the attribute allowlist and options, to
      # keep that ordering.
      if preprocess_error = static_import_loop_preprocess_error(hash)
        raise StaticImportLoopPreprocessError.new(
          origin_error_render_at(preprocess_error, source_file, source_map,
            source_map.try(&.at?(task_source_prefix(source_prefix, source_index)))))
      end

      # An unregistered with_<name>: is no loop keyword to Ansible: attribute
      # validation refuses it rc=4 (live-verified vs 2.21.6). Every with_ key is
      # checked - resolvable ones are rewritten, the rest refused (issue #2800).
      if with_keyword = first_unregistered_loop_keyword(hash)
        kind = handler ? "HandlerTaskInclude" : "TaskInclude"
        raise InvalidIncludeAttributeError.new(with_keyword, kind,
          include_attribute_render(with_keyword, kind, source_file, source_map, task_source_prefix(source_prefix, source_index)))
      end

      # Base.validate's isa='string' check on loop_with: runs inside
      # load_data, i.e. before check_options and before helpers.py's
      # import-loop refusal (live-verified vs 2.21.6).
      validate_loop_with_type(hash, handler ? "HandlerTaskInclude" : "TaskInclude",
        source_file, source_map, task_source_prefix(source_prefix, source_index))

      # Ansible's TaskInclude.check_options runs at PLAYBOOK-LOAD
      # time for import_tasks: (live-verified vs 2.19.11: a bad option, a
      # missing file, or apply: on the import aborts the whole run with
      # an "[ERROR]: ..." + Origin block and rc=4 before any play banner).
      file_rel = validate_task_include_options(
        written_directive_key(hash, "import_tasks"), import_value,
        include_merged_args(import_value, hash, source_file, source_map, source_prefix, source_index),
        source_file, source_map, source_prefix, source_index)
      unless file_rel
        # validate returned nil only for a container file: value (list or
        # mapping), which reaches real's path_dwim and crashes there
        # (issue #3279) - but the loop refusal below still wins over
        # that crash, as it does over a scalar's. Without a covered
        # section the missing-file refusal keeps the load fatal
        # instead of the old swallowed warning.
        if import_loop_value(hash)
          raise StaticImportLoopError.new(
            origin_error_render_at(
              "You cannot use loops on 'import_tasks' statements. You should use 'include_tasks' instead.",
              source_file, source_map,
              source_map.try(&.at?(task_source_prefix(source_prefix, source_index)))))
        end
        if crash_render = static_import_non_string_file_crash(import_value, source_prefix, role_path, handler)
          raise StaticImportNonStringFileError.new(crash_render)
        end
        raise StaticImportMissingFileError.new(static_import_missing_file_render(""))
      end

      # loops are checked AFTER check_options (helpers.py) and BEFORE the
      # path is templated/resolved: a looped import_tasks: is a whole-run
      # parser refusal, and it wins over a non-string file: value's
      # path_dwim crash. A null loop:/with_*: is NOT a loop (Task._loop is
      # None) and keeps the import working.
      if import_loop_value(hash)
        raise StaticImportLoopError.new(
          origin_error_render_at(
            "You cannot use loops on 'import_tasks' statements. You should use 'include_tasks' instead.",
            source_file, source_map,
            source_map.try(&.at?(task_source_prefix(source_prefix, source_index)))))
      end

      # Real dies at path_dwim on a non-string file: value BEFORE any file
      # existence check - the crash fires whatever the stringified value
      # would have resolved to (issue #1122).
      if crash_render = static_import_non_string_file_crash(import_value, source_prefix, role_path, handler)
        raise StaticImportNonStringFileError.new(crash_render)
      end

      # The import path templates against PARSE-time-known vars only (never facts),
      # plus this statement's vars:, extra-vars last. The same context is handed
      # to nested imports (Task.get_vars walks the parent include chain).
      sub_vars = known_vars ? known_vars.dup : Hash(String, JSON::Any).new
      if pb = playbook_dir
        sub_vars["playbook_dir"] = JSON::Any.new(File.expand_path(pb)) unless sub_vars.has_key?("playbook_dir")
      end
      if rp = role_path
        sub_vars["role_path"] = JSON::Any.new(rp) unless sub_vars.has_key?("role_path")
      end
      import_line_vars = yaml_vars_hash(hash["vars"]?)
      import_line_vars.each { |key, value| sub_vars[key] = value }
      RunOptions.extra_vars.each { |key, value| sub_vars[key] = value }
      child_known_vars = sub_vars
      if file_rel.includes?("{{")
        original_file_rel = file_rel
        begin
          file_rel = VarSubstitutor.new(vars: sub_vars).substitute(file_rel, strict: true)
        rescue ex : UndefinedVariableError
          # The render's source-map lookups must use the directive name
          # exactly as written - most roles use the FQCN spelling
          # (besmirzanaj.ansible_role_avast_antivirus's
          # `ansible.builtin.import_tasks:`), and a bare "import_tasks"
          # path lookup finds no node, dropping the whole Origin block
          # down to the terse generic parse-error print. The value's own
          # sub-path follows Ansible's TaskInclude arg shape: a mapping
          # value points at its file:/_raw_params value, a bare string at
          # itself.
          written_key = written_directive_key(hash, "import_tasks")
          value_key = nil
          if dict = import_value.as_h?
            arg_keys = dict.keys.map(&.to_s)
            value_key = arg_keys.includes?("file") ? "file" : (arg_keys.includes?("_raw_params") ? "_raw_params" : nil)
          end
          raise StaticImportUndefinedError.new(
            "Error when evaluating variable in import path '#{original_file_rel}': #{ex.message}\n" \
            "When using static imports, ensure that any variables used in their names are defined in " \
            "vars/vars_files or extra-vars passed in from the command line. Static imports cannot use " \
            "variables from facts or inventory sources like group or host vars.",
            static_import_undefined_render(original_file_rel, ex.message.to_s, source_file, source_map, source_prefix, source_index, written_key, value_key))
        end
      end

      # Ansible's observed behaviour: DataLoader.path_dwim_relative falls
      # back to the playbook directory when a role's import target is
      # missing, so the error names the playbook-dir path.
      resolved_path = resolve_include_path(file_rel, file_dir, playbook_dir ? File.expand_path(playbook_dir) : nil)
      # Typed fatal, not a bare string raise: ansible-playbook
      # hard-stops the whole run here (see
      # StaticImportMissingFileError's own comment), and a bare Exception
      # was swallowed by parse_tasks's generic per-task rescue into a
      # warning + silent drop of the import (lucascbeyeler.zimbra,
      # round 900185).
      raise StaticImportMissingFileError.new(static_import_missing_file_render(resolved_path)) unless File.exists?(resolved_path)

      # Matches Ansible's ordering: the notice prints (at -vv) before any
      # nested imports inside the file itself are loaded.
      record_static_import(resolved_path)

      imported_content = begin
        Vault.maybe_decrypt(File.read(resolved_path))
      rescue ex : IO::Error
        raise StaticImportUnreadableFileError.new(resolved_path, ex)
      end
      # A statically imported file can carry `!unsafe` scalars like any
      # other source; unmarked, their conditionals would be evaluated.
      UnsafeValues.mark_yaml_text(imported_content, resolved_path)
      # The import target goes through Ansible's DataLoader too, so the
      # unquoted-template refusal applies to it like to any other file
      # (before the parse, matching Ansible's load-time refusal).
      check_template_quoting(resolved_path, imported_content)
      # The imported file goes through real's YAML loader too, so a syntax
      # error is the same whole-run "[ERROR]: YAML parsing failed: ..."
      # refusal (rc=4) - not the generic per-task warning krikri's outer
      # rescue produced (the message also names the wrong file shape).
      imported_yaml = begin
        YAML.parse(imported_content)
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(resolved_path, imported_content, ex)
      end
      imported_source_map = YamlSourceMap.scan(imported_content)
      # The imported file goes through Ansible's own DataLoader too, so
      # duplicate keys in it warn the same way the playbook's own do.
      warn_duplicate_map_keys(resolved_path, imported_source_map)
      # A falsy tasks document (comment-only, empty, false, 0, "") is zero tasks
      # with the warn-empty-import warning, not an error (live-verified vs 2.21.6).
      # Only truthy non-lists are refused below.
      if tasks_document_falsy?(imported_yaml)
        warn_empty_import(resolved_path)
        return [] of Task
      end
      imported_task_list = imported_yaml.as_a?
      unless imported_task_list
        raise ImportedTasksNotListError.new(
          tasks_document_not_list_render("included task files must contain a list of tasks", resolved_path, imported_yaml, imported_source_map))
      end
      # ansible-core's load_list_of_tasks asserts on any non-mapping
      # entry (nil entries are skipped by load_list_of_blocks before that
      # check), and Block._load turns the assertion into a malformed-block
      # parser error naming the whole list.
      if first_malformed_imported_list(imported_yaml)
        raise MalformedImportedTasksError.new(malformed_imported_tasks_render(resolved_path, imported_yaml, imported_source_map))
      end

      # become:/become_user: on the import_tasks: line apply to every inlined task:
      # temporarily ambient via play save/set/restore (as parse_block_task), so a
      # child's own become: still wins and the import line only fills the gap.
      saved_become = play.become?
      saved_become_expr = play.become_expr
      saved_become_user = play.become_user
      saved_become_flags = play.become_flags
      saved_become_method = play.become_method
      saved_keyword_origins = play.inherited_keyword_origins
      saved_become_invalid = play.become_invalid
      saved_invalid_keywords = play.invalid_keywords
      play.invalid_keywords = layer_invalid_keywords(saved_invalid_keywords, hash) do |keyword|
        keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, keyword)
      end
      saved_no_log_scope = play.no_log_scope
      play.no_log_scope = written_no_log_scope(hash, source_file, source_map, source_prefix, source_index) || saved_no_log_scope
      play.become = resolve_become(hash, play)
      if hash["become"]?
        play.become_invalid = invalid_bool_keyword_text(hash["become"]?)
        play.become_expr = become_expr(hash)
      end
      play.become_user = hash["become_user"]?.try { |v| safe_yaml_to_string(v) } || play.become_user
      play.become_flags = hash["become_flags"]?.try { |v| safe_yaml_to_string(v) } || play.become_flags
      play.become_method = hash["become_method"]?.try { |v| safe_yaml_to_string(v) } || play.become_method
      # The import line's own become-family keywords become the ambient
      # default for the tasks it inlines, so their value tokens' positions
      # must travel with them: real labels an inlined task's keyword
      # failure at the line that actually wrote the value (this very
      # import line), even though the failing task's mapping lives in the
      # imported file (issue #1213, Alex2357.enable-vino).
      play.inherited_keyword_origins = merge_keyword_origins(saved_keyword_origins, ambient_keyword_origins(hash, source_file, source_map, source_prefix, source_index))
      # ensure-restore, not fall-through-restore: if the child parse
      # raises (a parse error, or a nested import), the play's become
      # must still be restored - a clobbered play.become would silently
      # leak this import's escalation into every task parsed AFTER it
      # (same reasoning as parse_block_task's own ensure-restore).
      begin
        imported_tasks = parse_tasks(imported_task_list, play, "task in imported #{resolved_path}", File.dirname(resolved_path), child_known_vars, role_path, playbook_dir, File.expand_path(resolved_path), imported_source_map, handler: handler)
      ensure
        play.become = saved_become
        play.become_expr = saved_become_expr
        play.become_user = saved_become_user
        play.become_flags = saved_become_flags
        play.become_method = saved_become_method
        play.become_invalid = saved_become_invalid
        play.invalid_keywords = saved_invalid_keywords
        play.inherited_keyword_origins = saved_keyword_origins
        play.no_log_scope = saved_no_log_scope
      end

      import_when = hash["when"]?.try { |v| optional_condition_to_string(v) }
      import_when_list = hash["when"]?.try { |v| condition_to_list(v) }
      import_non_string_clauses = hash["when"]?.try { |v| non_string_condition_clauses(v) }
      # Per-clause import when: positions (issue #328): real evaluates the
      # import's clauses FIRST against each inlined task, so its
      # conditional-failure chain's "caused by" Origin names the failing
      # clause's own token in the IMPORTING file - a list item's own line
      # for the list form, the when: value token for a scalar. The merged
      # condition can no longer be re-located by scanning the child's file
      # (no such text there), conditioned exactly as below.
      import_when_origins = nil
      if import_when && source_file && source_map
        import_origin_prefix = task_source_prefix(source_prefix, source_index)
        import_origin_path = File.expand_path(source_file)
        if (import_when_yaml = hash["when"]?) && (import_when_items = import_when_yaml.as_a?)
          parsed_origins = Hash(String, {String, Int32, Int32}).new
          import_when_items.each_with_index do |item, item_idx|
            clause = safe_yaml_to_string(item).strip
            next if clause.empty?
            next unless (pos = source_map.at?("#{import_origin_prefix}/when/#{item_idx}"))
            parsed_origins[clause] = {import_origin_path, pos[0], pos[1]}
          end
          import_when_origins = parsed_origins unless parsed_origins.empty?
        elsif (when_pos_scalar = source_map.at?("#{import_origin_prefix}/when"))
          import_when_origins = {import_when => {import_origin_path, when_pos_scalar[0], when_pos_scalar[1]}}
        end
      end
      # A scalar `tags: never` (or any single tag) on an import_tasks:/
      # import_role: statement is as valid as the list form - real tags
      # the imported task tree with it either way.
      import_tags = hash["tags"]?.try { |tags_yaml| flatten_tag_list(tags_yaml) } || [] of String
      # The import line's ignore_errors: is inherited by every task the
      # import statically inlines, exactly like when:/tags:/notify:
      # propagation below - real's FieldAttribute inherit rule applies the
      # statement's keywords to each inlined child (the child's own explicit
      # ignore_errors: wins; issue #1121, live-verified vs 2.19.11).
      import_ignore = hash["ignore_errors"]?.try { |v| parse_ignore_errors(v) }
      import_ignore_expr = template_expression(hash["ignore_errors"]?)
      import_ignore_written = !hash["ignore_errors"]?.nil?
      # notify: on the import_tasks: line propagates to every inlined task (each
      # notifies independently; Ansible dedups the handler run).
      import_notify = hash["notify"]?.try { |v| v.as_s? ? [v.as_s] : v.as_a.map(&.as_s) } || [] of String
      # `delegate_to:` on the import_tasks: line applies to every task the
      # import statically inlines, exactly like when:/tags:/notify:/vars:/
      # become: above (Ansible applies import-line keywords to all inlined
      # tasks) - a child task's OWN delegate_to: wins, this only fills the
      # gap (robertdebock.cups, round 1500129).
      import_delegate = hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
      import_vars = import_line_vars
      # The when: value token's position real decorates a failing imported
      # task's conditional with, held out for the block-descendant
      # propagation below: real labels a child reached through an imported
      # `block:` with the IMPORTING file's token exactly like its parent
      # (fatal line's ` at '<main.yml>:5:9'` and the chain's "caused by"
      # Origin, issue #333, ivansible.lin_rclone), so the same record the
      # parent stamp itself uses must travel onto the block's children.
      import_inherited_origin = nil
      if import_when && hash["when"]?.try(&.as_a?).nil? && source_file &&
         (when_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/when")))
        import_inherited_origin = {File.expand_path(source_file), when_pos[0], when_pos[1]}
      end

      imported_tasks.each do |task|
        if import_when
          # Parent when: is PREPENDED: Ansible short-circuits left-to-right, so a false
          # parent gate must skip the file without evaluating a child's operands
          # (which may reference vars a skipped inner task never registered).
          # Capture the child's own forms before the prepend overwrites them.
          own_when_condition = task.when_condition
          own_when_condition_list = task.when_condition_list
          # Real's two-level conditional-failure chain points the "caused
          # by" Origin of an inlined import task's undefined-when failure
          # at the IMPORTING file's `when:` value token (issue #252,
          # Jooho.okd_prerequisites), which the executor can't find in the
          # task's own file because the when: lives here, on the import
          # line. Only a child with no own when: qualifies - with one, the
          # merged condition spans both files and the child's own site is
          # still locatable in its file.
          if own_when_condition.nil? && own_when_condition_list.nil? &&
             task.inherited_when_origin.nil? &&
             hash["when"]?.try(&.as_a?).nil? && (import_source = source_file) &&
             (when_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/when")))
            task.inherited_when_origin = {File.expand_path(import_source), when_pos[0], when_pos[1]}
          end
          # Every inlined child gets the import's clause positions (#328), not just the
          # childless case: a merged failing import clause must Origin at the importing
          # file. Doubly-inlined: the OUTERMOST import's stamp wins.
          if import_when_origins
            child_origins = task.imported_when_origins ||= Hash(String, {String, Int32, Int32}).new
            import_when_origins.each { |text, origin| child_origins[text] = origin }
          end
          task.when_condition = task.when_condition ? "(#{import_when}) and (#{task.when_condition})" : import_when
          # List form of the prepend above. Rebuild whenever either side is/is-becomes
          # list-strict - a scalar parent gate must not vanish behind a child's list
          # (the executor prefers the list), and scalar+scalar stays ALWAYS a list:
          # real strict-checks import and child when: as separate conditionals.
          parent_items = import_when_list || [import_when]
          own_items = own_when_condition_list || (own_when_condition ? [own_when_condition.as(String)] : [] of String)
          task.when_condition_list = parent_items + own_items
          task.add_non_string_when_clauses(import_non_string_clauses)
          PlaybookParser.record_parent_chain_when([task], parent_items, import_when_origins)
          # A block: task's children never got the stamps above - their
          # when: only arrives at RUN time (execute_block's
          # inherit_when_condition), and by then a strict-conditional
          # failure inside a plain child needs real's importing-file
          # labeling the parent's stamps provided before moving on
          # (issue #333: ivansible.lin_rclone's install.yml first task is
          # a `block:` whose child fails tasks/main.yml's
          # `when: lin_rclone_mounts |d([],true)` - krikri printed the
          # fatal line without the ` at ...` clause and no chain block at
          # all, where real prints the two-level chain).
          propagate_import_when_origins(task.block_tasks || [] of Task, import_when_origins, import_inherited_origin)
          propagate_import_when_origins(task.rescue_tasks || [] of Task, import_when_origins, import_inherited_origin)
          propagate_import_when_origins(task.always_tasks || [] of Task, import_when_origins, import_inherited_origin)
        end
        task.tags = (task.tags + import_tags).uniq
        # The import's tags are a STATIC context push (Ansible gives them
        # to every imported task and, via the import's implicit block, to
        # anything those tasks include at run time) - so they go into the
        # inherited context too, not just the task's own tags. Without
        # this, an import_tasks: nested include_tasks:'d file's inner
        # tasks would lose the import's tags at the second selection pass
        # (live-verified vs 2.19.11: `import_tasks: x, tags: [it]` where
        # x include_tasks:'s an untagged inner file - `--tags it` runs the
        # inner task in real Ansible).
        task.inherited_tags = (task.inherited_tags + import_tags).uniq
        unless import_notify.empty?
          task.notify = ((task.notify || [] of String) + import_notify).uniq
        end
        # The import line's vars: are a PARENT block's vars - a child
        # task's own vars: (or the block vars: it was parsed under) win a
        # name collision. Overwriting here made the import line beat the
        # child, so `import_tasks: x vars: {v: import}` around a child
        # `vars: {v: child}` printed import where real prints child
        # (live-verified vs 2.21.6).
        import_vars.each { |key, value| task.vars[key] = value unless task.vars.has_key?(key) }
        # Only when the import line itself wrote ignore_errors: - a nil
        # value must not clobber an ignore_errors: the child inherited
        # from the play (same precedence reasoning as
        # apply_play_ignore_errors: the nearest definition wins).
        if import_ignore_written
          if task.ignore_errors_explicit?
            unless task.inherited_ignore_errors_set?
              task.inherited_ignore_errors = import_ignore || false
              task.inherited_ignore_errors_expr = import_ignore_expr
              task.inherited_ignore_errors_set = true
            end
          else
            task.ignore_errors = import_ignore || false
            task.ignore_errors_expr = import_ignore_expr
          end
        end
        # The import line's delegate_to: fills the gap only - a child
        # task that sets its own keeps it (see import_delegate above).
        if import_delegate && task.delegate_to.nil?
          task.delegate_to = import_delegate
          # Real ansible prints `ok: [testhost -> localhost]` for every
          # task inside an imported `block:` (robertdebock.haproxy's
          # assert.yml): the import's delegate_to: reaches the block's
          # children, not just the block task itself.
          propagate_delegate_to_descendants(task.block_tasks || [] of Task, import_delegate)
          propagate_delegate_to_descendants(task.rescue_tasks || [] of Task, import_delegate)
          propagate_delegate_to_descendants(task.always_tasks || [] of Task, import_delegate)
        end
      end

      imported_tasks
    end

    # try_parse_import_tasks's helper (#333): stamps import clause positions onto
    # block descendants too (the child's when: only appears at run time). The
    # outermost import's record wins per clause text.
    private def self.propagate_import_when_origins(tasks : Array(Task), when_map : Hash(String, {String, Int32, Int32})?, inherited_origin : {String, Int32, Int32}?) : Nil
      tasks.each do |child|
        if when_map
          origins = child.imported_when_origins ||= Hash(String, {String, Int32, Int32}).new
          when_map.each { |text, origin| origins[text] = origin }
        end
        # Same qualification as the parent's own inherited_when_origin
        # stamp above: only a child with no own when: - with one, the
        # merged condition spans both files and the child's own site is
        # still locatable in its file.
        child.inherited_when_origin = inherited_origin if inherited_origin &&
                                                          child.inherited_when_origin.nil? &&
                                                          child.when_condition.nil? && child.when_condition_list.nil?
        propagate_import_when_origins(child.block_tasks || [] of Task, when_map, inherited_origin)
        propagate_import_when_origins(child.rescue_tasks || [] of Task, when_map, inherited_origin)
        propagate_import_when_origins(child.always_tasks || [] of Task, when_map, inherited_origin)
      end
    end

    # Records static-import/roles: when: clauses onto spliced tasks as the PARENT
    # CHAIN they carry in Ansible (see BlockInheritedWhen), alongside the merged
    # when_condition and per-clause origins.
    def self.record_parent_chain_when(tasks : Array(Task), clauses : Array(String), origins : Hash(String, {String, Int32, Int32})? = nil) : Nil
      return if clauses.empty?
      tasks.each do |task|
        outer = task.block_inherited_when
        # Outermost first: a later (outer) import prepends its clauses in
        # front of the chain already recorded, the same order
        # inherit_when_condition merges them into when_condition_list.
        chain = clauses + (outer.try(&.conditions) || [] of String)
        merged_origins = outer.try(&.origins)
        if origins
          merged = merged_origins ? merged_origins.dup : Hash(String, {String, Int32, Int32}).new
          origins.each { |clause, origin| merged[clause] = origin }
          merged_origins = merged
        end
        condition = chain.size == 1 ? chain.first : chain.map { |clause| "(#{clause})" }.join(" and ")
        task.block_inherited_when = BlockInheritedWhen.new(condition, chain, merged_origins)
      end
    end

    # Loop source keywords that support a plain literal (array or hash) at
    # parse time, in the same priority order used when picking a loop
    # source in parse_task. Checked here for a scalar "{{ ... }}" template
    # value once none of them matched literally.
    LOOP_TEMPLATE_KEYS = %w[loop with_items with_list with_dict with_nested with_together with_indexed_items]

    # Keywords whose value IS the item list (loop:/with_* list forms): a
    # single-element array holding one bare {{ }} is a whole-list template.
    # with_nested:/with_together: excluded - independent factors/columns.
    LOOP_ARRAY_WRAPPED_TEMPLATE_KEYS = %w[loop with_items with_list with_dict with_indexed_items]

    # Whether a loop source string is a template to resolve at run time - a
    # `!unsafe` one is a literal term like any other string.
    private def self.templated_source?(key : String, text : String) : Bool
      text.includes?("{{") && !UnsafeValues.unsafe_for?(key, text)
    end

    # The scalar (non-array, non-{{ }}) with_items:/with_list: value as ONE
    # literal loop item - see the parse branch. nil for every other shape.
    private def self.scalar_with_items_value(task_hash : Hash(YAML::Any, YAML::Any)) : JSON::Any?
      ["with_items", "with_list"].each do |key|
        value = task_hash[key]?
        next unless value
        next if value.as_a? || value.as_h?
        if str = value.as_s?
          next if str.includes?("{{")
          return JSON::Any.new(str)
        elsif i = value.as_i?
          return JSON::Any.new(i.to_i64)
        elsif b = value.as_bool?
          return JSON::Any.new(b)
        end
      end
      nil
    end

    # The scalar (non-array, non-hash) with_dict: value as the ONE literal
    # lookup TERM real hands the dict plugin. Ansible's
    # listify_lookup_plugin_terms runs with convert_bare=False, so a bare
    # `with_dict: ldap_auth_config` is NEVER a variable reference: the text
    # itself is the term and the dict lookup refuses it as a non-Mapping
    # (mickengland.ldap-auth-client's own task, issue #1597). nil for every
    # other shape: the hash/list forms and a `{{ ... }}` template have their
    # own branches, and the value-less form fails real's parse instead.
    private def self.scalar_with_dict_value(task_hash : Hash(YAML::Any, YAML::Any)) : JSON::Any?
      value = task_hash["with_dict"]?
      return nil unless value
      return nil if value.raw.nil? || value.as_a? || value.as_h?
      return nil if value.as_s?.try(&.includes?("{{"))
      JSON.parse(value.to_json)
    end

    # The scalar (non-array, non-hash, non-{{ }}) value of the FIRST
    # matching loop-source keyword as ONE literal lookup TERM - see the
    # with_nested:/with_together:/with_indexed_items: parse branches.
    # Ansible's listify_lookup_plugin_terms runs with convert_bare=False,
    # so a bare `with_indexed_items: my_list` is never a variable
    # reference: the text itself is the term. nil for every other shape -
    # the array forms and `{{ ... }}` templates have their own branches.
    private def self.scalar_loop_source_value(task_hash : Hash(YAML::Any, YAML::Any), keys : Array(String)) : JSON::Any?
      keys.each do |key|
        value = task_hash[key]?
        next unless value
        next if value.raw.nil? || value.as_a? || value.as_h?
        next if value.as_s?.try(&.includes?("{{"))
        return JSON.parse(value.to_json)
      end
      nil
    end

    # with_sequence: resolves per host at finalization; non-text terms and
    # config-refused specs are TASK failures in real, never parse errors -
    # deferred to the executor's loop-lookup error (issue #2804). Literals
    # real generates are expanded here.
    private def self.parse_with_sequence(task : Task, with_sequence : YAML::Any)
      case raw = with_sequence.raw
      when String
        if raw.includes?("{{")
          # A templated spec (end="{{ n | int - 1 }}") can only be expanded
          # once the host vars exist. Real strips the scalar FIRST, so the
          # stored text is the stripped one.
          defer_with_sequence(task, [raw.strip])
        else
          begin
            task.loop_items = LoopResolver.with_sequence(raw.strip)
          rescue LookupPlugins::SequenceSpecError
            defer_with_sequence(task, [raw.strip])
          end
        end
        task.loop_sequence_scalar = true
      when Array(YAML::Any)
        # List elements are NOT stripped (real strips only a scalar term):
        # `[" 5 "]` reaches the plugin as " 5 " and is refused.
        terms = [] of String
        typed_error = nil
        raw.each do |element|
          if text = element.as_s?
            terms << text
          else
            typed_error = sequence_typed_term_error(element)
            break
          end
        end
        if typed_error
          task.loop_template_kind = "with_sequence"
          # Keep the text terms BEFORE the refused one: real processes the
          # list in order, so an earlier term's own failure wins.
          task.loop_sequence_terms = terms
          task.loop_sequence_type_error = typed_error
        elsif terms.any?(&.includes?("{{"))
          defer_with_sequence(task, terms)
        else
          begin
            items = [] of JSON::Any
            terms.each { |term| items.concat(LoopResolver.with_sequence(term)) }
            task.loop_items = items
          rescue LookupPlugins::SequenceSpecError
            defer_with_sequence(task, terms)
          end
        end
      else
        # Defensive: a null source is refused earlier by the task
        # preprocess ("you must specify a value when using ...").
        task.loop_template_kind = "with_sequence"
        task.loop_sequence_type_error = sequence_typed_term_error(with_sequence)
      end
    end

    private def self.defer_with_sequence(task : Task, terms : Array(String))
      task.loop_template_kind = "with_sequence"
      task.loop_sequence_terms = terms
    end

    # The plugin's TypeError for a term whose YAML type is not text, worded
    # exactly as real wraps it (issue #2804).
    private def self.sequence_typed_term_error(value : YAML::Any) : String
      json = JSON.parse(value.to_json)
      LoopResolver.with_sequence_typed_term_error(
        LoopResolver.sequence_term_repr(json),
        LoopResolver.sequence_term_type_name(json))
    end

    # If task_hash has one of the loop-source keywords set to a scalar
    # string that looks like a Jinja variable reference (rather than a
    # literal inline list/dict), return {keyword, template string}.
    private def self.find_loop_template(task_hash : Hash(YAML::Any, YAML::Any)) : {String, String, Bool}?
      LOOP_TEMPLATE_KEYS.each do |key|
        value = task_hash[key]?
        next unless value
        # Direct scalar form: `with_items: "{{ some_list | ... }}"`
        if str = value.as_s?
          return {key, str, false} if str.includes?("{{")
          next
        end
        # Single-element array form: `with_items: ["{{ some_list | ... }}"]`.
        # Ansible flattens with_items one level, so a one-element list
        # holding a template that expands to a list becomes that list.
        # dev-sec os_hardening's yum gpg-check writes it this way, with a
        # `map(attribute='path')` / `difference(...)` filter chain inside.
        # Only for the keywords whose value IS the item list - see
        # LOOP_ARRAY_WRAPPED_TEMPLATE_KEYS for why with_nested:/with_together:
        # are handled by their own branches instead.
        next unless LOOP_ARRAY_WRAPPED_TEMPLATE_KEYS.includes?(key)
        # Only a lone bare {{ }} element is a whole-list template; an element that
        # merely embeds a template is one literal item (rendered as a string).
        if arr = value.as_a?
          if arr.size == 1
            inner = arr.first?.try(&.as_s?)
            # Exactly ONE {{ }} span and nothing beside it (not even a space, #2493):
            # anything else stays one literal item. Rerender.whole_span_exact? is the
            # rule (incl. Jinja's trailing-newline drop). !unsafe elements are literal.
            next if inner && UnsafeValues.unsafe_for?(key, inner)
            return {key, inner, true} if inner && VariableSubstitutor::Rerender.whole_span_exact?(inner)
          end
        end
      end
      nil
    end

    # The loop items of a LITERAL with_list: value, shared by every
    # task-parsing entry point. with_list: is loop: under its legacy name -
    # Ansible rewrites it to the same `loop:` machinery (live-verified
    # against ansible-core 2.19.11), so unlike with_items: its value is
    # already the item list with no flattening, and a scalar literal is a
    # single item.
    private def self.parse_with_list_items(value : YAML::Any) : Array(JSON::Any)
      if arr = value.as_a?
        arr.map { |item| JSON.parse(item.to_json) }
      else
        [JSON.parse(value.to_json)]
      end
    end

    # Dedicated parsers for legacy loop keywords, shared by task and dynamic
    # include parsers (TaskInclude/IncludeRole carry the same loop attributes;
    # live-verified vs 2.21.6, issue #2920). True when matched; the generic
    # fallback chain must not swallow a with_ only it can resolve.
    private def self.parse_native_loop_keywords(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Bool
      if with_dict = task_hash["with_dict"]?.try(&.as_h?)
        hash = Hash(String, JSON::Any).new
        with_dict.each { |k, v| hash[k.to_s] = JSON.parse(v.to_json) }
        task.loop_items = LoopResolver.with_dict(hash)
      elsif with_dict_terms = task_hash["with_dict"]?.try(&.as_a?)
        # with_dict: given as a LIST (damianlewis.octobercms's own
        # configure-app.yml): the list goes to the dict LOOKUP plugin as its
        # terms, so each element is one dictionary whose entries each become
        # a {'key','value'} item (live-verified vs ansible-core 2.21.6: a
        # list of single-key dicts iterates one item per element, a
        # multi-key dict one item per entry). The old parse only recognized
        # the hash form, so the list form fell through every branch and the
        # task ran ONCE with `item` unbound ("'item' is undefined" at arg
        # finalization) where real iterates the elements.
        if with_dict_terms.all?(&.as_h?)
          task.loop_items = with_dict_terms.flat_map do |term|
            entries = Hash(String, JSON::Any).new
            term.as_h.each { |k, v| entries[k.to_s] = JSON.parse(v.to_json) }
            LoopResolver.with_dict(entries)
          end
        else
          # A non-dictionary term fails the WHOLE task at the dict lookup's
          # own type refusal - the lookup validates every term before any
          # item is produced, so the task never runs partially, and the
          # error's bodyless Origin: <unknown> block is executor-shaped.
          # Keep the raw terms and defer, like loop_nested_sources above.
          task.loop_dict_terms = JSON.parse(with_dict_terms.to_json)
        end
      elsif with_dict_term = scalar_with_dict_value(task_hash)
        # A BARE scalar with_dict: source is one literal lookup TERM, never
        # a variable name - see scalar_with_dict_value. Deferred to the
        # executor so the dict lookup's own refusal channel prints the
        # bodyless Origin: <unknown> block and bare registered msg; the
        # old parse matched no branch at all, so the task ran ONCE with
        # `item` unbound ("'item' is undefined" at arg finalization) where
        # real fails the lookup (issue #1597).
        task.loop_dict_terms = JSON::Any.new([with_dict_term])
      elsif with_nested = task_hash["with_nested"]?.try(&.as_a?)
        # A scalar entry containing {{ }} is a templated SOURCE (usually a
        # whole-list variable reference), not a literal one-item list - its
        # real size is only knowable once the variable context exists, so
        # defer the whole cartesian product to the executor
        # (resolve_loop_nested). Only a fully-literal array resolves at
        # parse time below; an embedded-template literal defers too, and
        # its substituted string is iterated per character by the
        # executor, exactly like the literal string terms handled here.
        if with_nested.any? { |entry| (str = entry.as_s?) && templated_source?("with_nested", str) }
          task.loop_nested_sources = with_nested.map do |entry|
            if entry.as_a?
              JSON.parse(entry.to_json).to_json
            else
              safe_yaml_to_string(entry)
            end
          end
        else
          lists = with_nested.map do |entry|
            if sub = entry.as_a?
              sub.map { |item| JSON.parse(item.to_json) }
            else
              # A literal STRING term is itself the sequence Ansible
              # iterates - one element per CHARACTER (`with_nested: [cd,
              # [1]]` yields [c,1] then [d,1], live-verified against
              # ansible-core 2.19.11), not the whole string as one element.
              LoopResolver.source_term_elements(JSON.parse(entry.to_json))
            end
          end
          task.loop_items = LoopResolver.with_nested(lists)
        end
      elsif with_nested_scalar = scalar_loop_source_value(task_hash, ["with_nested"])
        # A BARE scalar with_nested: source is ONE literal lookup term and
        # the nested lookup iterates a term as a sequence, so a string
        # contributes one character per product: `with_nested: cd` yields
        # item=['c'] then ['d'] (live-verified against ansible-core
        # 2.21.6). The old parse matched no branch at all, so the task ran
        # ONCE with `item` unbound.
        task.loop_items = LoopResolver.with_nested([LoopResolver.source_term_elements(with_nested_scalar)])
      elsif with_together = task_hash["with_together"]?.try(&.as_a?)
        # Same templated-source test as with_nested above: a `{{ var }}`
        # scalar entry is a whole-list SOURCE whose real size (including
        # zero - manala.accounts defaults its lists to []) is only knowable
        # once the variable context exists, so defer the whole elementwise
        # zip to the executor (resolve_loop_together); a fully-literal
        # array resolves at parse time.
        if with_together.any? { |entry| (str = entry.as_s?) && templated_source?("with_together", str) }
          task.loop_together_sources = with_together.map do |entry|
            if entry.as_a?
              JSON.parse(entry.to_json).to_json
            else
              safe_yaml_to_string(entry)
            end
          end
        else
          lists = with_together.map do |entry|
            if sub = entry.as_a?
              sub.map { |item| JSON.parse(item.to_json) }
            else
              # Same per-CHARACTER string-term iteration as with_nested
              # above (`with_together: [cd, [1]]` yields [c,1] then
              # [d,None], live-verified against ansible-core 2.19.11).
              LoopResolver.source_term_elements(JSON.parse(entry.to_json))
            end
          end
          task.loop_items = LoopResolver.with_together(lists)
        end
      elsif with_together_scalar = scalar_loop_source_value(task_hash, ["with_together"])
        # Same single-literal-term handling as the with_nested: scalar
        # branch above: `with_together: cd` zips one character per row,
        # yielding item=['c'] then ['d'] (live-verified against
        # ansible-core 2.21.6).
        task.loop_items = LoopResolver.with_together([LoopResolver.source_term_elements(with_together_scalar)])
      elsif with_sequence = task_hash["with_sequence"]?
        parse_with_sequence(task, with_sequence)
      elsif with_indexed_items = task_hash["with_indexed_items"]?.try(&.as_a?)
        items = with_indexed_items.map { |item| JSON.parse(item.to_json) }
        task.loop_items = LoopResolver.with_indexed_items(items)
      elsif with_indexed_scalar = scalar_loop_source_value(task_hash, ["with_indexed_items"])
        # A BARE scalar with_indexed_items: source is ONE lookup term, so
        # the indexed_items lookup enumerates that single term and yields
        # [0, "my_list"] (live-verified against ansible-core 2.21.6) - one
        # item, not one pair per character. The old parse matched no
        # branch, so the task ran ONCE with `item` unbound.
        task.loop_items = LoopResolver.with_indexed_items([with_indexed_scalar])
      elsif with_first_found = task_hash["with_first_found"]?
        task.loop_first_found = parse_first_found(with_first_found)
        task.loop_first_found_skip = first_found_skip?(with_first_found)
        task.loop_first_found_string_form = first_found_string_form?(with_first_found)
        task.loop_first_found_paths = parse_first_found_paths(with_first_found)
      elsif with_fileglob = task_hash["with_fileglob"]?
        task.loop_fileglob = if with_fileglob.as_a?
                               with_fileglob.as_a.map(&.as_s)
                             else
                               [with_fileglob.as_s]
                             end
      elsif with_file = task_hash["with_file"]?
        task.loop_file = if with_file.as_a?
                           with_file.as_a.map(&.as_s)
                         else
                           [with_file.as_s]
                         end
      elsif with_flattened = (task_hash["with_flattened"]? || task_hash["with_community.general.flattened"]?)
        # with_flattened: (short alias) sources are stored verbatim in parsed YAML
        # shape for TaskExecutor#resolve_loop_flattened at run time; a scalar
        # single template source wraps as a one-element array.
        task.loop_flattened = if arr = with_flattened.as_a?
                                arr.map { |item| JSON.parse(item.to_json) }
                              else
                                [JSON.parse(with_flattened.to_json)]
                              end
      elsif with_subelements = task_hash["with_subelements"]?
        parse_subelements_source(task, with_subelements)
      elsif with_filetree = task_hash["with_community.general.filetree"]? || task_hash["with_filetree"]?
        # Both spellings of the filetree loop keyword: collection-qualified
        # and bare legacy (Ansible resolves bare `with_filetree:` to
        # community.general's filetree lookup, issue #1137). The directories
        # to walk - an array of sources, or one scalar source - kept as raw
        # strings and resolved at execution time; see
        # TaskExecutor#resolve_loop_filetree.
        task.loop_filetree = if arr = with_filetree.as_a?
                               arr.map { |item| safe_yaml_to_string(item) }
                             else
                               [safe_yaml_to_string(with_filetree)]
                             end
      else
        return false
      end
      true
    end

    # Loop keywords consumed by their own dedicated parser branches above
    # (plus loop: itself) - a with_-prefixed key on this list never reaches
    # the generic lookup-loop fallback below.
    GENERIC_LOOKUP_LOOP_SKIP = %w[
      loop with_items with_dict with_nested with_together with_indexed_items
      with_sequence with_first_found with_fileglob with_file with_subelements
      with_flattened with_community.general.flattened with_community.general.filetree
      with_filetree
    ]

    # Finds the FIRST `with_<lookup>:` task key that no dedicated branch
    # handles (with_url:, with_lines:, with_env:, with_pipe:, ...) and
    # returns {plugin_name, terms}. Ansible's ModuleArgsParser/Task
    # machinery treats ANY with_-prefixed key as a legacy loop keyword, so
    # an unknown-looking one is still a loop over that lookup plugin's
    # result, not a module param. A scalar value is one lookup term; a
    # YAML sequence is one term PER ELEMENT, and an element that resolves to
    # a list stays that one term (Task._get_loop_items). The third member of
    # the result marks the scalar form.
    private def self.find_generic_lookup_loop(task_hash : Hash(YAML::Any, YAML::Any)) : {String, Array(JSON::Any), Bool}?
      task_hash.each do |key, value|
        key_str = key.to_s
        next unless key_str.starts_with?("with_")
        next if GENERIC_LOOKUP_LOOP_SKIP.includes?(key_str)
        next if LOOP_TEMPLATE_KEYS.includes?(key_str)
        plugin = key_str.sub(/^with_/, "")
          .sub(/^ansible\.builtin\./, "")
          .sub(/^ansible\.legacy\./, "")
          .sub(/^community\.general\./, "")
        if arr = value.as_a?
          return {plugin, arr.map { |item| JSON.parse(item.to_json) }, false}
        end
        return {plugin, [JSON.parse(value.to_json)], true}
      end
      nil
    end

    # Parse an `environment:` keyword value in either accepted form -
    # the literal dict (values stringified, `{{ }}` templates left raw
    # for execution-time substitution) or a single templated string
    # that must evaluate to the dict at run time. Returns nil for an
    # absent or null value: ansible-playbook treats a null environment
    # as "no environment" and runs the task normally, so a bare
    # `environment:` key must not be stringified into an empty raw
    # string (the executor's env finalization JSON.parses that raw
    # value, which would crash on "" before the task ever ran -
    # lifeofguenter.nginx round 5250092).
    private def self.parse_environment_value(value : YAML::Any?) : Hash(String, String) | String | Nil
      return nil if value.nil? || value.raw.nil?
      if env_yaml = value.as_h?
        env_hash = Hash(String, String).new
        env_yaml.each { |key, entry| env_hash[key.to_s] = stringify_value(entry) }
        return env_hash
      end
      safe_yaml_to_string(value)
    end

    # C.MODULE_REQUIRE_ARGS - the free-form actions mod_args skips in its
    # `_ansible_` prefix check.
    RESERVED_PARAM_FREEFORM_ACTIONS = Set{
      "command", "shell", "raw", "script", "win_command", "win_shell",
      "ansible.builtin.command", "ansible.builtin.shell", "ansible.builtin.raw",
      "ansible.builtin.script", "ansible.builtin.win_command", "ansible.builtin.win_shell",
      "ansible.legacy.command", "ansible.legacy.shell", "ansible.legacy.raw",
      "ansible.legacy.script", "ansible.legacy.win_command", "ansible.legacy.win_shell",
      "ansible.windows.win_command", "ansible.windows.win_shell",
    }

    private def self.reserved_param_freeform?(written : String, resolved : String) : Bool
      RESERVED_PARAM_FREEFORM_ACTIONS.includes?(written) || RESERVED_PARAM_FREEFORM_ACTIONS.includes?(resolved)
    end

    # The module name ansible's record_deprecation echoes for a builtin
    # apt_key/apt_repository deprecation, plus its position-less Origin
    # excerpt when the resolution path rebuilt the name from an untagged
    # candidate (nil keeps the positioned Origin at the module key).
    private def self.builtin_deprecation_details(module_name : String, task_collections : Array(String)) : {String, String?}
      bare_name = module_name.split(".").last || module_name
      if module_name.includes?(".")
        if module_name.starts_with?("ansible.legacy.")
          # The ansible.legacy. spelling resolves through the
          # builtin-runtime's bare key after stripping the prefix, and that
          # untagged path loses the task position and the qualification
          # (live-verified vs ansible-core 2.21.6).
          {bare_name, bare_name}
        else
          {module_name, nil}
        end
      elsif task_collections.empty?
        {bare_name, nil}
      else
        # A collections scope makes the loader try joined candidates such
        # as ansible.windows.apt_key; the ansible.legacy fallback (or an
        # ansible.builtin candidate when the scope names it first) is an
        # untagged string rebuilt from parts (live-verified vs 2.21.6).
        first_builtin = task_collections.find do |scope_collection|
          builtin_or_legacy_collection?(scope_collection)
        end
        spelling = first_builtin == "ansible.builtin" ? "ansible.builtin.#{bare_name}" : bare_name
        {spelling, spelling}
      end
    end

    # Parse a single task
    private def self.parse_task(yaml : YAML::Any, index : Int32, play : Play, file_dir : String, known_vars : Hash(String, JSON::Any)? = nil, role_path : String? = nil, playbook_dir : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", handler : Bool = false) : Task
      unless yaml.as_h?
        raise "Task must be a YAML mapping (hash)"
      end

      task_hash = yaml.as_h

      # Missing `name:` falls back to TASK [<resolved action>]; a null name:
      # behaves as missing, never raises (issue #11; live-verified vs 2.19.11).
      name = task_hash["name"]?.try(&.as_s?)

      # Real's load-time keyword VALUE type checks, in Base.load's own
      # order: collections is validated in preprocess_data first, _load_tags
      # runs during the attribute walk, Base.validate's isa='string' check
      # afterwards - so tags: wins over a bad name: on the same task
      # (live-verified vs 2.21.6, issue #2922).
      keyword_prefix = task_source_prefix(source_prefix, index)
      raise_role_include_handler(task_hash, source_file, source_map, keyword_prefix) if handler && !task_hash.has_key?("block")
      validate_collections_keyword(task_hash, source_file, source_map, keyword_prefix)
      validate_tags_keyword(task_hash, source_file, source_map, keyword_prefix)
      validate_name_keyword(task_hash, source_file, source_map, keyword_prefix)

      if block_yaml = task_hash["block"]?.try(&.as_a?)
        return parse_block_task(name || "block", task_hash, block_yaml, play, file_dir, known_vars, role_path, playbook_dir, source_file, source_map, source_prefix, index, handler)
      end

      # Task.preprocess_data's loop rewrite runs before every other
      # validation on non-block tasks (live-verified vs 2.21.6).
      raise_loop_preprocess_error(task_hash, source_file, source_map, task_source_prefix(source_prefix, index))

      if special_task = parse_special_directive_task(name, task_hash, play, file_dir, known_vars, role_path, playbook_dir, source_file, source_map, source_prefix, index, handler)
        return special_task
      end

      selected = select_task_module(name, task_hash, source_file, source_map, source_prefix, index)
      module_name = selected.module_name
      module_params = selected.module_params
      is_local_action = selected.is_local_action
      action_directive_form = selected.action_directive_form
      mapping_module_origin = selected.mapping_module_origin
      templated_action_string = selected.templated_action_string
      templated_action_site = selected.templated_action_site

      unless module_name
        # A task carrying only keywords (name:, environment:, ...) is a
        # whole-playbook load refusal in ansible-core 2.19.11 (rc=4,
        # "no module/action detected in task." + Origin), not a task to
        # skip - the rest of the play never runs.
        raise ConflictingActionStatementsError.new(
          "no module/action detected in task.",
          origin_error_render(
            "no module/action detected in task.",
            source_file, source_map, task_source_prefix(source_prefix, index)))
      end

      # `include:` (bare, ansible.builtin.include, or ansible.legacy.
      # include - NOT include_tasks:/include_role:/include_vars:, which
      # are unrelated, still-valid directives already excluded via
      # special_keys above) was removed from ansible-core entirely after
      # 2023-05-16 - ansible-playbook refuses to even START the run
      # when a playbook uses it, rather than skipping just that one task.
      # See RemovedActionError's own comment for why this needs to
      # bypass the normal graceful-degradation rescues.
      if module_name == "include" || module_name == "ansible.builtin.include" || module_name == "ansible.legacy.include"
        # ansible-core 2.19.4 exact removed-`include:` text (rc=1), printed on STDERR
        # with an Origin at the include: KEY (live-verified vs 2.19.11, issue #12).
        removed_message =
          "The 'ansible.builtin.include' action plugin has been removed. " \
          "Use include_tasks or import_tasks instead. This feature was " \
          "removed from ansible-core in a release after 2023-05-16."
        raise RemovedActionError.new(
          removed_message,
          origin_error_render(
            removed_message, source_file, source_map,
            task_source_prefix(source_prefix, index)))
      end

      deprecation_info = task_deprecation_info(module_name, task_hash, play, role_path, playbook_dir, action_directive_form, templated_action_string, mapping_module_origin, source_file, source_map, source_prefix, index)
      task_collections = deprecation_info.task_collections
      directive_deprecation_spelling = deprecation_info.directive_deprecation_spelling
      directive_deprecation_origin = deprecation_info.directive_deprecation_origin
      module_deprecation_spelling = deprecation_info.module_deprecation_spelling

      # A `static:` beside a NON-include action is ansible-core's own
      # attribute-validation refusal (rc=4; live-verified vs 2.19.11:
      # `- debug:` + `static: no` → "'static' is not a valid attribute
      # for a Task" + the invalid_task_attribute_failed suppression
      # line, Origin at the static: key). The include-family forms are
      # NOT handled here: bare `include:` already died as removed above
      # (that error wins in Ansible too), and include_tasks:/import_-
      # tasks:/include_role: reach their own TaskInclude/IncludeRole
      # attribute validation in their own parse paths.
      if task_hash["static"]? && module_name
        static_message = "'static' is not a valid attribute for a Task\n" \
                         "This error can be suppressed as a warning using the " \
                         "\"invalid_task_attribute_failed\" configuration"
        # The source map records the static: entry's VALUE position;
        # Ansible's Origin points at the KEY itself (live-verified:
        # `      static: no` → column 7, the 's'), so walk back to the
        # key's own column on the same line.
        static_pos = key_origin_pos(source_file, source_map.try(&.at?("#{task_source_prefix(source_prefix, index)}/static")), "static")
        static_render = origin_error_render_at(
          static_message, source_file, source_map, static_pos)
        raise InvalidTaskAttributeError.new(static_message, static_render)
      end

      resolved = resolve_task_module(module_name, play, task_collections, role_path, playbook_dir, action_directive_form, templated_action_string, source_file, source_map, source_prefix, index)
      as_written_module_name = resolved.as_written_module_name
      resolved_module_name = resolved.resolved_module_name
      unavailable_module_name = resolved.unavailable_module_name
      directive_module_unresolvable = resolved.directive_module_unresolvable
      module_name = resolved_module_name || module_name

      task = build_parsed_task(name, as_written_module_name, module_name, module_params, task_hash, task_collections, directive_deprecation_spelling, directive_deprecation_origin, module_deprecation_spelling, unavailable_module_name, directive_module_unresolvable, templated_action_string, templated_action_site, mapping_module_origin, action_directive_form, source_file, source_map, source_prefix, index)
      apply_task_keywords(task, task_hash, play, handler, is_local_action, source_file, source_map, source_prefix, index)

      task
    end

    private def self.build_parsed_task(name : String?, as_written_module_name : String, module_name : String, module_params : YAML::Any?, task_hash : Hash(YAML::Any, YAML::Any), task_collections : Array(String), directive_deprecation_spelling : String?, directive_deprecation_origin : String?, module_deprecation_spelling : String?, unavailable_module_name : String?, directive_module_unresolvable : Bool, templated_action_string : String?, templated_action_site : {String, Int32, Int32}?, mapping_module_origin : {Int32, Int32}?, action_directive_form : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : Task
      task = Task.new(name || as_written_module_name, module_name)
      task.action_name = as_written_module_name
      task.directive_deprecation_spelling = directive_deprecation_spelling
      task.directive_deprecation_origin = directive_deprecation_origin
      task.module_deprecation_spelling = module_deprecation_spelling
      task.collection_scope = task_collections
      task.has_explicit_name = !name.nil?
      if templated_action_string
        task.templated_action = templated_action_string
        task.templated_action_site = templated_action_site
        # A dict-form directive's args: payload is static (only the module
        # name is templated), so it can still be shaped at parse time; the
        # string form's params only exist once the module name resolves.
        task.params = (mp3 = module_params) && mp3.as_h? ? parse_module_params(mp3, module_name) : Hash(String, String).new
        task.literal_params = (mp3 && mp3.as_h?) ? literal_param_values(mp3, task.params) : nil
        task.module_args_string_form = true if module_params.try(&.as_s?)
      else
        task.unavailable_module = unavailable_module_name
        # The definitively-unresolvable directive name rides the lazy
        # unavailable_module flow (so a when:-false task still skips
        # through the executor's existing paths) with the reached-task
        # failure stamped on - see Task#unresolvable_directive_module.
        if directive_module_unresolvable
          task.unresolvable_directive_module = true
          task.unresolvable_directive_name = as_written_module_name
          if source_file && (line_col = mapping_module_origin)
            task.unresolvable_directive_origin = {source_file, line_col[0], line_col[1]}
          end
        end
        # Params are parsed even for an unavailable module now: a
        # role-private `library/<name>.py` module runs through the
        # py_module runner (see PythonModuleRunner), and its argument
        # dict IS these params - previously they were dropped here, so
        # the module always ran with empty args.
        params_yaml = module_params || raise "BUG: module_params missing"
        task.params = parse_module_params(params_yaml, module_name)
        task.literal_params = literal_param_values(params_yaml, task.params)
        task.module_args_string_form = true if module_params.try(&.as_s?)
      end

      unless reserved_param_freeform?(as_written_module_name, module_name)
        task.params.each_key do |param_key|
          next unless param_key.starts_with?("_ansible_")
          message = "Invalid parameter specified beginning with keyword '_ansible_' for action '#{as_written_module_name}': '#{param_key}'. The prefix '_ansible_' is reserved for internal use only."
          raise InvalidReservedParamError.new("[ERROR]: #{message}\n")
        end
      end

      # args: - a sibling keyword (not nested inside the module's own
      # key) for extra params on a free-form module, Ansible's own
      # idiom for command/shell's own stdin:/chdir:/creates:/etc when
      # the module's own value is a bare command string rather than a
      # dict (`command: "wg pubkey"` / `args: {stdin: "{{ key }}"}`).
      # Previously not in special_keys at all (risking being misread as
      # the module name itself if it happened to sort first) and never
      # merged into task.params regardless - githubixx.ansible_role_
      # wireguard's own public-key derivation feeds the private key via
      # exactly this pattern; without the merge, `wg pubkey` always ran
      # with empty stdin, always "Key is not the correct length or
      # format" - a confusing failure with no evident tie back to args:
      # never being read.
      if args_yaml = task_hash["args"]?.try(&.as_h?)
        args_params = parse_module_params(YAML::Any.new(args_yaml), module_name)
        args_params.each do |key, value|
          task.params[key] = value
          task.args_supplied_keys << key
        end
        if typed_args = literal_param_values(YAML::Any.new(args_yaml), args_params)
          (task.literal_params ||= Hash(String, LiteralParam).new).merge!(typed_args)
        end
      end

      # raw: is an ACTION plugin (ansible/plugins/action/raw.py) that reads
      # only `_raw_params` and `executable` out of the task's args and
      # silently ignores every other key - which is why the legacy
      # `args: {warn: no}` idiom (from before command/shell/raw lost their
      # `warn` parameter in 2.11) still appears on raw: tasks in published
      # roles and costs real ansible nothing. This engine dispatches raw:
      # through the shell plugin, whose argspec REFUSES `warn`, so
      # amtega.python's own gather raw task failed with "Unsupported
      # parameters for (ansible.legacy.command) module: warn" and no
      # stdout - and the set_fact reading `python_os_result.stdout` then
      # died on the missing key where real failed much later at the
      # version test (issue #2416, live-verified vs 2.21.6: raw with
      # `args: {warn: no}` runs and registers stdout normally).
      if raw_action_name?(as_written_module_name)
        # `cmd` is this engine's own wire name for a BARE-STRING raw's
        # command text (parse_module_params' RAW_COMMAND_MODULES branch),
        # which real parses into `_raw_params` and runs - so it survives.
        # The MAPPING form's `cmd:` is a param real ignores like every
        # other non-`_raw_params` key (see
        # raw_missing_raw_params_failure), so it falls out here with them.
        kept_params = task.module_args_string_form? ? {"_raw_params", "cmd", "executable"} : {"_raw_params", "executable"}
        task.params.select! { |key, _| kept_params.includes?(key) }
        task.literal_params.try(&.select! { |key, _| kept_params.includes?(key) })
      end

      # The legacy k=v merge deprecation (issue #792): keyed off the
      # AS-WRITTEN module key (both the source-map path and real's
      # check_raw set membership use the spelling as written) and the
      # bare presence of an `args:` keyword - real warns for an `args:`
      # of any shape, null included.
      unless action_directive_form
        warn_legacy_kv_args_deprecation(source_file, source_map,
          "#{task_source_prefix(source_prefix, index)}/#{as_written_module_name}",
          as_written_module_name, module_params, task_hash.has_key?("args"))
      end
      task
    end

    private def self.resolve_task_module(module_name : String, play : Play, task_collections : Array(String), role_path : String?, playbook_dir : String?, action_directive_form : Bool, templated_action_string : String?, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : ResolvedTaskModule
      # Check if plugin is available - resolving a bare (non-FQCN) name
      # like `getent:` against ansible.builtin/etc first, same as
      # Ansible's own module search path. The fallback task name (for a
      # missing `name:`) uses the AS-WRITTEN action name, not the
      # FQCN-resolved one - Ansible's `TASK [debug]` banner echoes
      # the source spelling, not `ansible.builtin.debug`.
      as_written_module_name = module_name
      directive_module_unresolvable = false
      if templated_action_string
        # Never unavailable/skipped - resolved (or failed) at run time.
        resolved_module_name = nil
        unavailable_module_name = nil
      else
        # ModuleArgsParser calls the plugin loader for every bare module key
        # while parsing the task, so an invalid `collections:` entry ahead
        # of the one that resolves the action produces real's "Error loading
        # plugin" warning at load time, tags- or when-filtered or not
        # (live-verified vs 2.21.6, issue #2922).
        warn_invalid_collection_references(module_name, task_collections, play, role_path, playbook_dir) unless action_directive_form
        resolved_module_name = resolve_module_name(module_name, task_collections, play.collection_root_dir)
        # A bare name served by role/playbook library/<name> shadows the collection
        # module it redirects to (issue #1140). External plugins are exempt (#1755).
        if resolved_module_name && AVAILABLE_PLUGINS.includes?(resolved_module_name) &&
           bare_name_with_library_source?(module_name, role_path, playbook_dir)
          resolved_module_name = nil
        end
        unavailable_module_name = resolved_module_name ? nil : module_name
        # Tombstoned names refuse the whole run at load (rc=1, even behind when:
        # false; live-verified vs 2.19.11) - checked via the RESOLVED FQCN ahead of
        # native handling. Bare names with a library/ source escape (#724).
        unless action_directive_form || bare_name_with_library_source?(module_name, role_path, playbook_dir)
          raise_unresolvable_module_error(module_name, resolved_module_name,
            source_file, source_map, task_source_prefix(source_prefix, index))
        end

        # ansible.builtin.py_module is only the internal library/ dispatch name: a
        # task written with it takes real's load refusal (live-verified vs 2.21.6);
        # the library/ escape for a bare py_module: file still applies.
        if resolved_module_name == "ansible.builtin.py_module" &&
           !action_directive_form &&
           !bare_name_with_library_source?(module_name, role_path, playbook_dir)
          raise_unresolved_module_refusal(module_name, source_file, source_map,
            task_source_prefix(source_prefix, index))
        end

        # Unresolvable names do NOT refuse the playbook: they take the executor's
        # unavailable-module flow (skips behind when:, exit(4) if reached). The
        # verdict only flavours legacy action: directives (#666/#2836). Adjacent
        # collections/ roots at the ENTRY playbook dir (#2816).
        adjacent_root = play.collection_root_dir || playbook_dir
        resolution = CollectionIndex.reference_resolves?(module_name, task_collections, role_path, playbook_dir)
        directive_module_unresolvable =
          action_directive_form &&
            !bare_name_with_library_source?(module_name, role_path, playbook_dir) &&
            definitively_unresolvable_name?(module_name, resolved_module_name, resolution, adjacent_root)

        unless resolved_module_name
          # Names krikri has not ported flow through with unavailable_module set (no
          # parse-time raise): Ansible resolves lazily after when:, and reached ones
          # are recorded in reachable_unavailable_modules for the final exit(4).
          # library/ sources shadow the tombstone table (#724).
          unless action_directive_form || bare_name_with_library_source?(module_name, role_path, playbook_dir)
            raise_unresolvable_module_error(module_name)
          end
          # Definitive-miss refusals at load (rc=4, even behind when: false): a bare
          # name redirected to a collection shipping no such module (#1986), and an
          # FQCN whose collection the capture never saw (#1909; #1155 undecidable).
          # Escapes: adjacent collections/ tree, collections: naming it, ansible.*.
          # action: directives exempt (#666/#2836).
          if module_name.includes?('.') && resolution[:resolves].nil? && !action_directive_form
            fqcn_parts = module_name.split('.')
            if fqcn_parts.size >= 3
              fqcn_ns = fqcn_parts[0]
              fqcn_coll = fqcn_parts[1]
              # Only the adjacent tree escapes: a `collections:` keyword
              # narrows bare-name search to installed collections, it never
              # conjures a collection real's loader cannot import.
              if fqcn_ns != "ansible" &&
                 !CollectionIndex.known_collection?(fqcn_ns, fqcn_coll) &&
                 !CollectionIndex.playbook_collection?(fqcn_ns, fqcn_coll, adjacent_root)
                raise_unresolved_module_refusal(module_name, source_file, source_map,
                  task_source_prefix(source_prefix, index))
              end
            end
          end
          # FQCNs with plugin-type SUBDIR segments (ns.coll.subdir.resource): a captured
          # release with no such package path is a definitive load refusal rc=4
          # (live-verified vs 2.21.6, issues #1253/#2246).
          if resolution[:resolves] == false && !action_directive_form
            fqcr_parts = module_name.split('.')
            if fqcr_parts.size >= 4 &&
               !CollectionIndex.playbook_collection?(fqcr_parts[0], fqcr_parts[1], adjacent_root)
              raise_unresolved_module_refusal(module_name, source_file, source_map,
                task_source_prefix(source_prefix, index))
            end
          end
          # A name the pinned release ships neither half of is a load refusal rc=4
          # (live-verified vs 2.21.6 with ansible.netcommon 8.1.0, issue #2497);
          # the playbook-adjacent collections/ tree is the escape.
          if !action_directive_form && CollectionIndex.pinned_release_ships_nothing?(module_name)
            absent_parts = module_name.split('.')
            if absent_parts.size >= 3 &&
               !CollectionIndex.playbook_collection?(absent_parts[0], absent_parts[1], adjacent_root)
              raise_unresolved_module_refusal(module_name, source_file, source_map,
                task_source_prefix(source_prefix, index))
            end
          end
          if !action_directive_form && !module_name.includes?('.') &&
             resolution[:resolves] == false &&
             (redirect_target = CollectionIndex.builtin_module_redirect(module_name))
            target_parts = redirect_target.split('.')
            scoped = target_parts.size >= 3 &&
                     (task_collections || [] of String).includes?("#{target_parts[0]}.#{target_parts[1]}")
            unless scoped || CollectionIndex.playbook_collection_provides?(redirect_target, adjacent_root)
              raise_unresolved_module_refusal(module_name, source_file, source_map,
                task_source_prefix(source_prefix, index))
            end
          end
          # Names baked tables prove unresolvable refuse at LOAD, rc=4 (live-verified
          # vs 2.21.6) - real resolves actions while loading. Escapes: library/,
          # external plugins (#1755), adjacent collections/. action: stays lazy.
          if !action_directive_form && resolution[:resolves] == false &&
             !unresolved_name_escape?(module_name, role_path, playbook_dir, adjacent_root)
            raise_unresolved_module_refusal(module_name, source_file, source_map,
              task_source_prefix(source_prefix, index))
          end
        end
      end
      ResolvedTaskModule.new(as_written_module_name, resolved_module_name, unavailable_module_name, directive_module_unresolvable)
    end

    private def self.task_deprecation_info(module_name : String?, task_hash : Hash(YAML::Any, YAML::Any), play : Play, role_path : String?, playbook_dir : String?, action_directive_form : Bool, templated_action_string : String?, mapping_module_origin : {Int32, Int32}?, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : TaskDeprecationInfo
      # ansible-core resolves each task's module at task-load time
      # (ModuleArgsParser.parse -> _get_action_context -> the plugin
      # loader's record_deprecation), which is where a collection
      # redirect's own deprecation warning prints: per parsed task, once
      # per distinct message per run (the Display dedups), handlers and
      # role tasks included, when:-gated or not, and under --list-tasks
      # too (live-verified vs 2.19.11). Hooked INSIDE parse_task - the
      # one entry every task parse flows through (plays, pre/post_tasks,
      # handlers, blocks, imports, roles, and the run-time include_tasks
      # parses) - rather than after a whole task list parses, because a
      # LATER task's load-time refusal (a removed `include:`) aborts the
      # whole list's parse: hakamine.c6-zabbix uses community.mysql.mysql_db
      # a few tasks ahead of a bare `include:`, and real prints the
      # mysql_db [DEPRECATION WARNING] before that task's [ERROR] while a
      # list-end hook lost every warning that preceded the aborting task
      # (issue #863).
      # A role's collection scope is its own meta/main.yml declaration
      # alone (roles never inherit the play's), a play task uses the play's
      # list, and a task's own `collections:` keyword replaces either with
      # the play's default collection prepended on a non-role task. The
      # scope is recorded on the Task (the executor's action-plugin scope
      # uses it), feeds bare-name resolution for an external module plugin
      # (issue #1757), feeds the mapping-form check, and lets a templated
      # `action:` name resolve through the play's default collection
      # (issue #2826). Computed before resolution and the deprecation
      # emission because both consume it.
      task_collections = task_hash["collections"]?.try do |collections_yaml|
        if list = collections_yaml.as_a?
          list.compact_map(&.as_s?)
        else
          (s = collections_yaml.as_s?) ? [s] : nil
        end
      end
      if task_collections && role_path.nil?
        if (collection = play.default_collection) && !task_collections.includes?(collection)
          task_collections.unshift(collection)
        end
      end
      task_collections = if task_collections
                           task_collections
                         elsif role_path
                           CollectionIndex.role_meta_collections(role_path)
                         else
                           play.collections
                         end

      directive_deprecation_spelling : String? = nil
      directive_deprecation_origin : String? = nil
      module_deprecation_spelling : String? = nil
      if module_name
        # Every load-time deprecation carries an Origin block: real renders
        # it from the YAML tag on the module-name string, so a spelling
        # whose resolution rebuilds that name from parts loses the tag and
        # prints the position-less `Origin: <unknown>` form with an excerpt
        # instead of the positioned one (issues #917/#918 for the
        # builtin-core entries, issue #973 for the collection redirects).
        # The source map records the downstream map value's position
        # instead, so scan upward from the task start for the key.
        positionless_excerpt : String? = nil
        deprecated = false
        if origin_carrying_builtin_deprecation?(module_name)
          deprecated = true
          spelling, excerpt = builtin_deprecation_details(module_name, task_collections)
          module_deprecation_spelling = spelling
          positionless_excerpt = excerpt
        elsif deprecation_fqcn = redirect_deprecation_fqcn(module_name)
          deprecated = true
          module_deprecation_spelling = deprecation_fqcn
          if deprecation_fqcn != module_name
            # A collection redirect resolved from a bare or ansible.legacy
            # spelling joins the collection onto the name, losing the tag -
            # real prints `Origin: <unknown>` with that FQCN as the whole
            # excerpt right after the warning line (live-verified vs
            # ansible-core 2.21.6 on `mysql_db:`, which is how the
            # net2grid.mysql-deploy role spells it). The as-written FQCN
            # keeps its tag and prints the positioned block below.
            positionless_excerpt = deprecation_fqcn
          end
        end
        module_deprecation_spelling = nil unless deprecated
        # A bare name a role's or the playbook's own `library/` serves
        # resolves to that file before any collection lookup (see
        # bare_name_with_library_source?), so the redirect the table above
        # just matched is never consulted and real prints no warning at
        # all (issue #2329 - webplates.xtrabackup's library/mysql_user.py
        # leaves its `mysql_user:` task silent, while the identical task
        # without the file warns). Checked only for a name the table
        # flagged: every other task would pay the filesystem lookups for
        # nothing.
        if deprecated && bare_name_with_library_source?(module_name, role_path, playbook_dir)
          deprecated = false
        end
        deprecation_origin =
          if !deprecated
            nil
          elsif excerpt = positionless_excerpt
            "Origin: <unknown>\n\n#{excerpt}"
          else
            deprecation_pos =
              if action_directive_form
                mapping_module_origin
              else
                source_map.try(&.at?("#{task_source_prefix(source_prefix, index)}/#{module_name}"))
              end
            if deprecation_pos
              line = deprecation_pos[0]
              if !action_directive_form && line > 0 && source_file && File.file?(source_file)
                # The source map records the map value's (nested) position,
                # but the Origin points at the module KEY's own line. Scan
                # upward from the value for the key when they differ.
                lines = File.read_lines(source_file)
                key_line = line
                (0...line).each do |i|
                  key_line = i + 1 if lines[i]?.try(&.includes?("#{module_name}:"))
                end
                src_line = lines[key_line - 1]?
                if src_line && (key_idx = src_line.index("#{module_name}:"))
                  deprecation_pos = {key_line, key_idx + 1}
                end
              end
              deprecation_origin_block(source_file, source_map, deprecation_pos)
            end
          end
        if deprecated && action_directive_form && !templated_action_string
          # Real resolves a legacy action:/local_action: module lazily per
          # host at execution (Task._post_validate_args), so an unreached or
          # when:-skipped task prints nothing and a reached one prints the
          # warning under its own TASK banner with an Origin at the
          # directive's module-name token (issue #3195).
          directive_deprecation_spelling = module_deprecation_spelling
          directive_deprecation_origin = deprecation_origin
        elsif deprecated
          ResultDisplay.emit_module_redirect_deprecation(module_deprecation_spelling, deprecation_origin)
        end
      end
      TaskDeprecationInfo.new(task_collections, directive_deprecation_spelling, directive_deprecation_origin, module_deprecation_spelling)
    end

    private def self.select_task_module(name : String?, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : SelectedModule
      # Find the module (first key that's not a special keyword). Built
      # once as a frozen Set constant (SPECIAL_KEYS above) - this used to
      # allocate a ~110-element array plus two map copies per parsed task,
      # then linear-scan them per key.
      #
      # Pre-2.0 Ansible top-level task attributes, removed for a long time
      # now but still found verbatim in old roles sitting alongside a real
      # module key (nickjj.mariadb/.postgres/.phpfpm's own tasks/main.yml,
      # all three independently) - ansible-core's ModuleArgsParser
      # recognizes this specific set and refuses to even START the run
      # ("[ERROR]: conflicting action statements: <module>, <legacy_key>"),
      # a whole-playbook-abort like RemovedActionError above but at the
      # PARSER's own rc=4, not RemovedActionError's rc=1 - see
      # ConflictingActionStatementsError's own comment. Not a per-task
      # failure. Excluded from the module-name search below
      # (rather than added to special_keys) so one of these appearing
      # BEFORE the Ansible module key in the YAML can't get mistaken for the
      # module itself either.
      legacy_conflicting_keys = ["sudo", "sudo_user", "sudo_pass", "su", "su_user", "su_pass", "always_run"]

      module_name = nil
      module_params = nil
      legacy_conflict_key = nil
      # ansible's load-time task parse runs mod_args with
      # skip_action_validation=True, which makes the FIRST unrecognized
      # key the action and any second one the conflict - so the message
      # names them in task-key order: `sudo_user:` above `file:` reports
      # "sudo_user, file", not "file, sudo_user"
      # (alekseenkoss77.influxdb-backup). An action:/local_action:
      # directive is resolved before that walk, so its module always
      # leads the message regardless of where the legacy key sits
      # (mrlesmithjr.lsi-megaraid).
      legacy_key_first = false
      module_from_directive = false
      # An action:/local_action: directive ANYWHERE in the task is resolved
      # before ModuleArgsParser's key walk, so it is always the
      # already-chosen action - no other key can become the type-checked
      # action itself. ansibl3.ubuntu_sunjava writes `sudo: yes` ABOVE
      # `action: apt_repository ...`; real 2.21.6 reports the conflict
      # ("conflicting action statements: apt_repository, sudo"), not the
      # `sudo: yes` bool type error a directive-less task would get.
      action_directive_present = !directive(task_hash, "action").nil? ||
                                 !directive(task_hash, "local_action").nil?

      task_hash.each do |key, value|
        key_str = key.to_s
        if legacy_conflicting_keys.includes?(key_str)
          # ansible-core's ModuleArgsParser has no notion of these as
          # attributes, so one written BEFORE the real module key is taken
          # as the action itself and type-checked first: `sudo: yes` above
          # `apt:` dies "unexpected parameter type in action: <class
          # 'bool'>", not the conflict (sprylab.tomcat-ubuntu) - unless a
          # directive already chose the action (see
          # action_directive_present above).
          if !action_directive_present && module_name.nil? && legacy_conflict_key.nil? &&
             (class_name = unexpected_meta_param_type(value))
            raise MetaActionTypeError.new(origin_error_render(
              "unexpected parameter type in action: <class '#{class_name}'>",
              source_file, source_map, task_source_prefix(source_prefix, index)))
          end
          legacy_key_first = module_name.nil?
          legacy_conflict_key = key_str
        elsif key_str == "static"
          # `static:` is a pre-2.x include-timeout hint that ansible-core
          # still parses as a TASK ATTRIBUTE (it belongs to TaskInclude/
          # IncludeRole), never a conflicting action - so it must not
          # trigger the conflict above nor be taken as the module itself
          # (AerisCloud.repos's `- include: amazon.yml` + `static: no`
          # wrongly died as "conflicting action statements: include,
          # static" instead of the include-removed error). Validated
          # against the resolved action after the loop below.
          next
        elsif !SPECIAL_KEYS.includes?(key_str) && !key_str.starts_with?("with_")
          # with_-prefixed keys are legacy LOOP keywords in Ansible
          # (any `with_<lookup>:`), never a module name - excluding them
          # here keeps a `with_url:` written before the module key from
          # being mistaken for the action itself.
          #
          # A SECOND non-keyword key beside the already-chosen action is
          # Ansible's own ModuleArgsParser conflict (live-verified
          # vs 2.19.11: an unknown `any_bogus_keyword:` beside debug:
          # refuses the whole playbook with "conflicting action
          # statements: <first>, <second>", named in task-key order, rc=4)
          # - not a silently-ignored extra key.
          if module_name
            raise ConflictingActionStatementsError.new(
              "conflicting action statements: #{module_name}, #{key_str}",
              origin_error_render(
                "conflicting action statements: #{module_name}, #{key_str}",
                source_file, source_map, task_source_prefix(source_prefix, index)))
          end
          module_name = key_str
          module_params = value
          # Ansible type-checks the chosen action's value right
          # here - a non-string, non-mapping scalar (bool/int/list
          # free-form value) is mod_args' "unexpected parameter type in
          # action: <class '...'>" whole-playbook abort (rc=4,
          # live-verified vs 2.19.11 with `any_bogus_keyword: yes`),
          # BEFORE any later key's conflict can fire.
          if class_name = unexpected_meta_param_type(value)
            raise MetaActionTypeError.new(origin_error_render(
              "unexpected parameter type in action: <class '#{class_name}'>",
              source_file, source_map, task_source_prefix(source_prefix, index)))
          end
        end
      end

      # Legacy `action:`/`local_action:` directives (round 192 -
      # stefangweichinger.ansible_rclone's handler `action: ansible.builtin.
      # setup` crashed the whole run). Ansible treats these as "run
      # this module", NOT as module names: the value is `<module> [k=v
      # args]` free-form (or a bare module name), or `{module: ...,
      # args: {...}}`; `local_action:` is the same idea plus
      # delegate-to-the-controller (applied after task.delegate_to's own
      # parse below). Resolving BEFORE the legacy-conflicting-keys check
      # is deliberate: Ansible's ModuleArgsParser resolves the
      # directive first, so `local_action: wait_for port=22` next to a
      # legacy `sudo:` reports "conflicting action statements: wait_for,
      # sudo" (mrlesmithjr.lsi-megaraid), not the literal directive key.
      is_local_action = false
      # Any form of an old-style `action:`/`local_action:` directive
      # (string, mapping or templated). Real parses these through
      # mod_args' _normalize_old_style_args, which never emits the legacy
      # k=v merge deprecation - only the plain module-key string form
      # (_normalize_new_style_args) does - so the flag excludes them from
      # the warning below. It also keeps a directive's module name OFF the
      # playbook-load refusal paths: real resolves such a name lazily, per
      # host, in Task._post_validate_args, for either directive - a
      # when:-gated task with an unresolvable name must therefore not
      # abort the load (issue #666's old `unless is_local_action`
      # exclusion kept a mapping local_action: on the bare-key refusal
      # path instead), while a reached one fails the task (rc=2,
      # "Cannot resolve '...' to an action or module.", issues #666 and
      # #2836).
      action_directive_form = false
      # The directive's module-name source token (1-based line, column) -
      # the mapping form's own `module:` VALUE, the free-form string's value
      # token - which the runtime failure chain's "caused by" Origin points
      # at (see Task#unresolvable_directive_origin).
      mapping_module_origin = nil.as({Int32, Int32}?)
      templated_action_string = nil.as(String?)
      templated_action_site = nil.as({String, Int32, Int32}?)
      if (directive_key = module_name) && ACTION_DIRECTIVE_KEYS.includes?(directive_key)
        action_directive_form = true
        module_from_directive = true
        is_local_action = module_name.includes?("local_action")
        if (mp = module_params) && (s = mp.as_s?)
          tokens = s.strip.split(/\s+/, 2)
          if tokens[0].includes?("{{")
            # The module NAME is a template (jdauphant.intellij's `action:
            # "{{ ansible_pkg_mgr }} state=present name={{ item }}"`) -
            # only resolvable at run time, so keep the whole free-form
            # string for the executor (Task#templated_action) instead of
            # pretending the raw text is an unimplemented plugin. The
            # WHOLE leading template expression becomes module_name (the
            # fallback task name and any pre-execution inspection see the
            # as-written spelling, like the dict form below) - real
            # renders `TASK [{{ pm }}]`, while the whitespace-split first
            # token truncates the name to `TASK [{{]`.
            templated_action_string = s.strip
            if value_pos = source_map.try(&.at?("#{task_source_prefix(source_prefix, index)}/#{directive_key}"))
              templated_action_site = {directive_key, value_pos[0], value_pos[1]}
            end
            module_name = s.strip[/\A(?:[^\s{]|\{\{.*?\}\})+/] || tokens[0]
          else
            module_name = tokens[0]
            rest = tokens[1]?
            module_params = rest && !rest.strip.empty? ? YAML::Any.new(rest) : YAML::Any.new(Hash(YAML::Any, YAML::Any).new)
            # The free-form string's value token (the whole `echo hi`
            # scalar, or its opening quote) is what real tags obj=
            # <module name> with, so the runtime unresolvable-module
            # chain's "caused by" Origin lands there - 4:15 in issue
            # #2836's repro, column 7 being the `action` key itself.
            mapping_module_origin = source_map.try(&.at?(
              "#{task_source_prefix(source_prefix, index)}/#{directive_key}"))
          end
        elsif (mp2 = module_params) && (h = mp2.as_h?)
          # Real 2.19.11 prints the same mapping-form deprecation for a
          # mapping `local_action:` as for a mapping `action:` (live
          # verified), with the Origin at the mapping's first key - and it
          # prints it at load, before either directive's lazy module
          # resolution ever runs.
          warn_action_mapping_deprecation(source_file, source_map,
            task_source_prefix(source_prefix, index), directive_key)
          mod = ""
          # Ansible's dict-form action:/local_action: directive
          # (`action: {module: X, name: Y, state: Z}`, no args: wrapper
          # needed - the exact syntax real docs describe, equivalent to
          # the free-form `action: "X name=Y state=Z"` string form
          # above) treats every sibling key OTHER than `module` as a
          # param directly. This previously only recognized an explicit
          # nested `args:` dict and silently DROPPED every other sibling
          # key - cchurch.admin-users' own `action: {module: "{{
          # ansible_pkg_mgr }}", name: ..., state: present}` (round
          # 811129/812021) lost `name:`/`state:` entirely, failing with
          # "Missing required parameter: name" even though Ansible
          # forwards them fine. args: (if also present) is merged in on
          # top of the direct siblings - not Ansible's own
          # documented dict-form syntax, but this engine already
          # supported it as a nesting convenience before this fix, and
          # existing callers rely on it.
          collected = Hash(YAML::Any, YAML::Any).new
          h.each do |k, v|
            ks = k.to_s
            if ks == "module"
              mod = v.to_s
            elsif ks == "args"
              if (nested = v.as_h?)
                nested.each { |nested_key, nested_value| collected[nested_key] = nested_value }
              end
            else
              collected[k] = v
            end
          end
          raise "action: is missing 'module' in task '#{name || "at index #{index + 1}"}'" if mod.empty?
          if mod.includes?("{{")
            templated_action_string = mod
            if value_pos = source_map.try(&.at?("#{task_source_prefix(source_prefix, index)}/#{directive_key}/module"))
              templated_action_site = {"module", value_pos[0], value_pos[1]}
            end
          end
          module_name = mod
          module_params = YAML::Any.new(collected)
          # The `module:` VALUE token's own source-map position - real
          # 2.19.11 pins the runtime unresolvable-module chain's "caused
          # by" Origin at it (the issue #666 repro's 6:17), distinct from
          # the task-level Origin at the task's name line. Captured for
          # every mapping-form directive; only a reached unresolvable one
          # ever renders it.
          mapping_module_origin = source_map.try(&.at?(
            "#{task_source_prefix(source_prefix, index)}/#{directive_key}/module"))
        end
      end

      if module_name && legacy_conflict_key
        first_name = module_from_directive || !legacy_key_first ? module_name : legacy_conflict_key
        second_name = first_name == module_name ? legacy_conflict_key : module_name
        raise ConflictingActionStatementsError.new(
          "conflicting action statements: #{first_name}, #{second_name}",
          origin_error_render(
            "conflicting action statements: #{first_name}, #{second_name}",
            source_file, source_map, task_source_prefix(source_prefix, index)))
      end
      SelectedModule.new(module_name, module_params, is_local_action, action_directive_form,
        mapping_module_origin, templated_action_string, templated_action_site)
    end

    private def self.parse_special_directive_task(name : String?, task_hash : Hash(YAML::Any, YAML::Any), play : Play, file_dir : String, known_vars : Hash(String, JSON::Any)?, role_path : String?, playbook_dir : String?, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32, handler : Bool) : Task?
      # extract of parse_task's special-directive dispatch (issue #3282)
      # include_tasks: - Ansible's TaskInclude.check_options runs at
      # playbook-load time for include_tasks: too (a bad option, a missing
      # file path or a bad apply: aborts the whole run with rc=4 before
      # any play banner, live-verified vs 2.19.11), even though the file
      # itself is only read at run time.
      if include_tasks_value = directive(task_hash, "include_tasks")
        include_tasks_written = written_directive_key(task_hash, "include_tasks")
        include_tasks_args = include_merged_args(
          include_tasks_value, task_hash, source_file, source_map, source_prefix, index)
        include_tasks_file = validate_task_include_options(
          include_tasks_written, include_tasks_value, include_tasks_args,
          source_file, source_map, source_prefix, index)
        unless include_tasks_file
          # As above: a container file: value crashes real's path_dwim at
          # run time (issue #3279), so record it natively and let the
          # executor counterfeit it.
          if (native = include_file_native_value(include_tasks_args)) && !handler
            task = parse_include_tasks(name || include_tasks_written, task_hash, "", play, file_dir,
              native, source_file, source_map, source_prefix, index, handler,
              include_tasks_args)
            task.has_explicit_name = !name.nil?
            task.written_action = include_tasks_written
            return task
          end
          # Real resolves a handler's include only when it is notified, so an
          # unnotified one must not refuse the run; degrade it instead.
          raise "include_tasks: missing a file path" if handler
          raise StaticImportMissingFileError.new(static_import_missing_file_render(""))
        end
        include_tasks_task = parse_include_tasks(name || include_tasks_written, task_hash, include_tasks_file, play, file_dir,
          include_file_native_value(include_tasks_args), source_file, source_map, source_prefix, index, handler,
          include_tasks_args)
        include_tasks_task.has_explicit_name = !name.nil?
        include_tasks_task.written_action = include_tasks_written
        if source_map
          # The value the deprecation's Origin points at: the free-form
          # scalar's own token, or the mapping form's file: (an explicit
          # _raw_params wins over file:, matching check_options).
          directive_prefix = "#{task_source_prefix(source_prefix, index)}/#{include_tasks_written}"
          dict = include_tasks_value.as_h?
          value_path = if dict && dict.has_key?("_raw_params")
                         "#{directive_prefix}/_raw_params"
                       elsif dict && dict.has_key?("file")
                         "#{directive_prefix}/file"
                       else
                         directive_prefix
                       end
          include_tasks_task.include_file_origin = source_map.at?(value_path) || source_map.at?(directive_prefix)
        end
        return include_tasks_task
      end

      if include_role_value = directive(task_hash, "include_role")
        include_role_args = include_role_merged_args(
          normalize_include_role_args(include_role_value, source_file, source_map, source_prefix, index),
          task_hash, source_file, source_map, source_prefix, index)
        include_role_task = parse_include_role(name, task_hash, written_directive_key(task_hash, "include_role"), include_role_args, play, file_dir, source_file: source_file, source_map: source_map, source_prefix: source_prefix, source_index: index, playbook_dir: playbook_dir)
        return include_role_task
      end

      # import_role: - Ansible resolves this statically at parse
      # time (so its tasks/handlers become part of the play up front,
      # unlike include_role's runtime dynamic inclusion). This codebase
      # doesn't do a true static splice for it; reusing include_role's
      # runtime machinery is a pragmatic approximation - the common case
      # (unconditional, non-looped import with vars:, e.g.
      # robertdebock.node_red's `import_role: name: robertdebock.
      # service`) behaves identically either way. Previously entirely
      # unhandled - "import_role" fell through to the module-name
      # dispatch below, failed plugin resolution, and the whole task was
      # silently dropped with only a yellow parse-warning (no TASK
      # header, no error surfaced in the run) - a role using it appeared
      # to just skip a step instead of failing loudly.
      # `static:` on import_role: is rejected the same way - Ansible
      # parses import_role: as an IncludeRole, which inherits TaskInclude's
      # attribute validation, and neither class has a `static` field, so the
      # error there names IncludeRole instead of TaskInclude (same shape and
      # rc=4 whole-playbook abort). See try_parse_import_tasks's matching
      # check for the ovirt.image-template provenance.
      if directive(task_hash, "import_role") && task_hash["static"]?
        raise InvalidIncludeAttributeError.new("static", "IncludeRole",
          include_attribute_render("static", "IncludeRole", source_file, source_map, task_source_prefix(source_prefix, index)))
      end

      if import_role_value = directive(task_hash, "import_role")
        # IncludeRole's attribute validation runs before its argument load
        # and the static role-name resolution below, so `listen:` wins over
        # a missing role (live-verified vs 2.21.6).
        validate_listen_attribute(task_hash, "IncludeRole", source_file, source_map, source_prefix, index)
        import_role_args = include_role_merged_args(
          normalize_include_role_args(import_role_value, source_file, source_map, source_prefix, index),
          task_hash, source_file, source_map, source_prefix, index)
        # Ansible's IncludeRole.load argument validation runs at playbook
        # load, BEFORE the static role-name resolution below (a bad
        # option or a missing name aborts the run with rc=4 even when
        # the role exists, live-verified vs 2.19.11).
        validate_include_role_args(written_directive_key(task_hash, "import_role"), import_role_args, source_file, source_map, source_prefix, index)
        # The loop refusal sits between IncludeRole.load's argument
        # checks (above) and the bool conversion below - see
        # parse_include_role's own copy of this check.
        if task_hash_has_loop?(task_hash)
          raise_static_import_loop_error("import_role", source_file, source_map, task_source_prefix(source_prefix, index))
        end
        # A dict-form name resolves its inner role for the existence
        # and static-template checks below (the effective name).
        effective_static_name = begin
          raw_nm = import_role_args["name"]? || import_role_args["role"]?
          if raw_nm && (inner_h = raw_nm.as_h?)
            (inner_h["role"]? || inner_h["name"]?).try(&.as_s?)
          else
            raw_nm.try(&.as_s?)
          end
        end
        # Real converts an import_role:'s own boolean keywords (public,
        # allow_duplicates, rolespec_validate, rescuable) as part of loading it -
        # BEFORE it resolves the role name, so an unconvertible value
        # aborts the whole run (rc=4, no play banner) even when the role
        # itself does not exist (live-verified vs 2.19.11). The dynamic
        # include_role: form fails the same value at run time instead -
        # see parse_include_role.
        if (bool_failure = RoleBoolKeywords.failure(import_role_args))
          if source_map && (pos = source_map.at?("#{task_source_prefix(source_prefix, index)}/#{written_directive_key(task_hash, "import_role")}/#{bool_failure.keyword}"))
            bool_failure.origin = pos
          end
          raise IncludeDirectiveError.new(role_bool_keyword_render(bool_failure, source_file))
        end
        # Like import_tasks:'s path, import_role:'s NAME is static -
        # Ansible resolves it before the run and refuses the whole
        # playbook if it can only be known from a fact. This engine
        # reused include_role's runtime path for import_role (see the
        # comment above), so the failure landed on that one task
        # mid-play, after earlier tasks had already run, instead of
        # stopping everything. Detecting it here restores Ansible's
        # blast radius: nothing runs at all.
        if role_name_raw = effective_static_name
          if role_name_raw.includes?("{{")
            # Resolved against the play's OWN vars, which Ansible
            # allows for a static import - only facts are off limits.
            # Substituting against an empty context would wrongly reject
            # `name: "{{ some_play_var }}"`.
            rendered = begin
              VarSubstitutor.new(vars: play.vars).substitute(role_name_raw, strict: true)
            rescue ex : UndefinedVariableError
              msg = ex.message || "role name is undefined"
              directive_prefix_un = "#{task_source_prefix(source_prefix, index)}/#{written_directive_key(task_hash, "import_role")}"
              name_key_un = import_role_args.has_key?("name") ? "name" : "role"
              pos_un = source_map.try(&.at?("#{directive_prefix_un}/#{name_key_un}")) || source_map.try(&.at?(directive_prefix_un))
              render_un = origin_error_render_at(msg, source_file, source_map, pos_un)
              raise StaticImportRoleUndefinedError.new(msg, render_un)
            end

            # A bare reference raises above; a FILTER CHAIN
            # (`{{ ansible_os_family | lower }}`) stays lenient by design
            # and comes back either still-templated or as the engine's
            # "undefined" sentinel. Either way the name could not be
            # known before the run, which is what Ansible refuses.
            # An EMPTY result counts too: `{{ x | lower }}` with x
            # undefined renders to "" here, not to the sentinel and not
            # still-templated. A role name can never legitimately be
            # empty, so this is safe as well as necessary.
            if rendered.includes?("{{") || rendered.strip == "undefined" || rendered.strip.empty?
              first_var = role_name_raw.match(/\{\{\s*([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1]) || role_name_raw
              msg_un = "'#{first_var}' is undefined"
              directive_prefix_un = "#{task_source_prefix(source_prefix, index)}/#{written_directive_key(task_hash, "import_role")}"
              name_key_un = import_role_args.has_key?("name") ? "name" : "role"
              pos_un = source_map.try(&.at?("#{directive_prefix_un}/#{name_key_un}")) || source_map.try(&.at?(directive_prefix_un))
              raise StaticImportRoleUndefinedError.new(msg_un, origin_error_render_at(msg_un, source_file, source_map, pos_un))
            end
          else
            # A literal (non-templated) name - Ansible resolves it
            # up front and refuses the WHOLE playbook if the role isn't
            # installed anywhere ("The role '<name>' was not found in:",
            # rc=1, zero tasks run), not a mid-play failure once this
            # one task is finally reached. Checked here (not deferred to
            # #parse_include_role, which has no existence check at all -
            # that's what let a role-private, never-installed cross-role
            # reference like this run 5 of the IMPORTING role's own
            # tasks before failing) so it's caught at the same static
            # parse time Ansible catches it at.
            # A static import_role: inside a ROLE's own tasks file names
            # roles relative to the PLAYBOOK (issue #742: sgaunet.devbox's
            # `import_role: {name: sgaunet.gh_role_installer, vars_from:
            # devbox}` sits in the devbox role's tasks) - resolving only
            # from the parsed file's dir declared the role "not found",
            # aborted this task's parse, and the enclosing preload's
            # blanket rescue then swallowed the error, silently disabling
            # the whole parse-time static chain for role-file imports.
            role_found = RoleLoader.role_exists?(role_name_raw, file_dir, play.collections, play.default_collection)
            role_found ||= playbook_dir ? RoleLoader.role_exists?(role_name_raw, playbook_dir, play.collections, play.default_collection) : false
            unless role_found
              # The search-path DISPLAY follows the playbook dir, not the
              # including file's own directory - Ansible's loader reports
              # the standard playbook-basedir list no matter how deep in
              # a role's tasks the import sits (2.19.11: import_role: in
              # roles/r3/tasks/sub/x.yml still reports
              # <playbook>/roles:...:<playbook>, not .../tasks/sub/roles).
              # Resolution itself (role_exists?) keeps its wider
              # role-relative search, which is a superset.
              message = RoleLoader.role_not_found_message(role_name_raw, playbook_dir || file_dir, role_task_collections(play), default_collection: play.default_collection)
              # Ansible's Origin for this raise points at the `name:` VALUE
              # (not the task's first key), live-verified vs 2.19.11. The
              # source map only has a `name` entry for the mapping form -
              # a k=v string form (`import_role: name=...`) has no `name`
              # KEY at all, and real points at the import_role VALUE's
              # first char there instead (site.yml:5:20), so fall back to
              # the value's own position when the name path is unmapped.
              directive_prefix = "#{task_source_prefix(source_prefix, index)}/#{written_directive_key(task_hash, "import_role")}"
              name_prefix = "#{directive_prefix}/name"
              render_prefix = (source_map && source_map.at?(name_prefix)) ? name_prefix : directive_prefix
              render = origin_error_render(
                message, source_file, source_map, render_prefix)
              raise RoleNotFoundError.new(message, render)
            end
          end
        end

        return parse_include_role(name, task_hash, written_directive_key(task_hash, "import_role"), import_role_args, play, file_dir, is_static: true, source_file: source_file, source_map: source_map, source_prefix: source_prefix, source_index: index, playbook_dir: playbook_dir)
      end

      if meta_yaml = directive(task_hash, "meta")
        # An unnamed meta: task's banner is the action AS WRITTEN (FQCN or
        # short) - real (2.20.1) prints `TASK [ansible.builtin.meta]` for
        # an unnamed `ansible.builtin.meta:` task, same echo-the-source-
        # spelling rule as every other unnamed task (issue #685).
        meta_task = parse_meta_task(name || written_directive_key(task_hash, "meta"), task_hash, meta_yaml, source_file, source_map, source_prefix, index, handler)
        meta_task.has_explicit_name = !name.nil?
        return meta_task
      end

      if include_vars_yaml = directive(task_hash, "include_vars")
        # An unnamed task's banner is the action AS WRITTEN (FQCN or short)
        written = ["include_vars", "ansible.builtin.include_vars", "ansible.legacy.include_vars"].find { |key| task_hash.has_key?(key) } || "include_vars"
        include_vars_task = parse_include_vars_task(name || written, task_hash, include_vars_yaml, source_file, source_map, source_prefix, index, play, handler)
        include_vars_task.has_explicit_name = !name.nil?
        return include_vars_task
      end

      # An inline (user-written) `validate_argument_spec:` task - real
      # ansible runs this controller-side action plugin anywhere, not just
      # as the role-synthesized validation task; krikri used to treat it
      # as an unimplemented module and merely skip it. Same pseudo-module
      # dispatch as include_vars above: the executor's
      # execute_validate_argument_spec handles it, so when:/ignore_errors:/
      # tags: keep behaving like any other controller-side task.
      if va_spec_yaml = directive(task_hash, "validate_argument_spec")
        # An unnamed task's banner is the action AS WRITTEN (FQCN or short)
        written = ["validate_argument_spec", "ansible.builtin.validate_argument_spec", "ansible.legacy.validate_argument_spec"].find { |key| task_hash.has_key?(key) } || "validate_argument_spec"
        va_spec_task = parse_validate_argument_spec_task(name || written, task_hash, va_spec_yaml, play, handler, source_file, source_map, source_prefix, index)
        va_spec_task.has_explicit_name = !name.nil?
        return va_spec_task
      end
    end

    private def self.apply_task_keywords(task : Task, task_hash : Hash(YAML::Any, YAML::Any), play : Play, handler : Bool, is_local_action : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : Nil
      # Parse task-level settings - FIXED to handle boolean values safely
      parse_common_task_attributes(task, task_hash, play, handler ? "Handler" : "Task", source_file, source_map, source_prefix, index)
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, index)
      # Task's own check_mode: wins; unset falls back to the ambient
      # play/block scope (play.check_mode is temporarily the enclosing
      # block's value while its children parse - see parse_block_task).
      # Ansible's own precedence is task > block > play, and
      # `check_mode:` is a legal keyword at ALL three levels - it was
      # only ever read at task level here, so a play- or block-level
      # `check_mode: true` (simulate) let command/shell/raw/script tasks
      # execute for real where Ansible only simulated, and a play-
      # or block-level `check_mode: false` (force real execution) was
      # skipped under --check where Ansible really ran them
      # (live-verified against ansible-core 2.19.11).
      if (own_check_mode = parse_optional_bool_or_template(task_hash["check_mode"]?)).nil? &&
         (own_check_mode_expr = template_expression(task_hash["check_mode"]?)).nil?
        task.check_mode = play.check_mode?
        task.check_mode_expr = play.check_mode_expr
      else
        task.inherited_check_mode = play.check_mode?
        task.inherited_check_mode_expr = play.check_mode_expr
        task.check_mode = own_check_mode
        task.check_mode_expr = own_check_mode_expr
      end
      if (own_diff_mode = parse_optional_bool_or_template(task_hash["diff"]?)).nil? &&
         (own_diff_mode_expr = template_expression(task_hash["diff"]?)).nil?
        task.diff_mode = play.diff_mode?
        task.diff_mode_expr = play.diff_mode_expr
      else
        task.inherited_diff_mode = play.diff_mode?
        task.inherited_diff_mode_expr = play.diff_mode_expr
        task.diff_mode = own_diff_mode
        task.diff_mode_expr = own_diff_mode_expr
      end
      task.check_mode_invalid = invalid_bool_keyword_text(task_hash["check_mode"]?)
      task.diff_mode_invalid = invalid_bool_keyword_text(task_hash["diff"]?)
      apply_become_keywords(task, task_hash, play)

      # Parse environment: - Ansible's per-task env-var-setting
      # keyword, used throughout konstruktoid-hardening (PATH overrides
      # around several `command:`/`shell:` tasks, `DEBIAN_FRONTEND:
      # noninteractive` around package installs). Previously not in
      # special_keys at all, so the parser misread "environment" itself
      # as the *module name* to dispatch on - failing plugin resolution
      # ("Plugin not available: environment") and silently skipping the
      # entire task, not just the env-var setting. Values are kept as
      # raw (unsubstituted) strings here, same as task.params - real
      # {{ }} substitution happens at execution time once the vars
      # context exists.
      case parsed_env = parse_environment_value(task_hash["environment"]?)
      when Hash(String, String)
        task.environment = parsed_env
      when String
        # String form - a single template that must evaluate to the
        # env-var dict at run time (see Task#environment_raw); a literal
        # non-hash falls through instead of being silently dropped.
        task.environment_raw = parsed_env
      end
      # Whatever the play and any enclosing block set as their own
      # environment: (the ambient layer list) applies to this task too;
      # the executor overlays the task's own env on top of it.
      task.inherited_environment = play.environment_layers
      task.inherited_environment_origins = play.environment_layer_origins

      # Parse loop / with_* (checked in this priority order; first match wins,
      # matching how Ansible only honors one loop source per task)
      #
      # Single-element-array template form first: `with_items: ["{{ list | ... }}"]`
      # (or loop:) is how roles write a one-item literal array holding a
      # template that expands to a list - Ansible flattens with_items one
      # level, so it becomes that list. Must be checked before the literal
      # array branch below, which would otherwise treat the array as one
      # literal item equal to the "{{ ... }}" string.
      if template_loop = find_loop_template(task_hash)
        task.loop_template_kind = template_loop[0]
        task.loop_template = template_loop[1]
        task.loop_template_array_wrapped = template_loop[2]
      elsif loop_scalar = task_hash["loop"]?.try(&.as_s?)
        # A BARE (no {{ }}) scalar loop: source - real TEMPLATES it (a
        # bare word renders as itself) and then type-fails: "The `loop`
        # value must resolve to a 'list', not 'str'." (probed vs 2.19.11
        # 2026-10-10). Routing it through the runtime template resolver
        # gives exactly that shape (the resolver's non-list typing).
        task.loop_template_kind = "loop"
        task.loop_template = loop_scalar
      elsif loop_yaml = task_hash["loop"]?.try(&.as_a?)
        task.loop = loop_yaml.map { |item| JSON.parse(item.to_json) }
        task.loop_items = task.loop
        # Literal lists need no templating, but ansible still pins an
        # undefined-item failure's Origin under the keyword that carried
        # the list (with_items: vs loop:) - issue #228.
        task.loop_literal_kind = "loop"
      elsif with_items = task_hash["with_items"]?.try(&.as_a?)
        task.loop = with_items.map { |item| JSON.parse(item.to_json) }
        task.loop_items = task.loop
        task.loop_items_needs_flatten = true
        task.loop_literal_kind = "with_items"
      elsif with_list = task_hash["with_list"]?
        # with_list: IS loop: under its legacy name - see parse_with_list_items.
        task.loop_items = parse_with_list_items(with_list)
      elsif with_items_scalar = scalar_with_items_value(task_hash)
        # A BARE scalar with_items:/with_list: source (no {{ }}) is ONE
        # literal item - real wraps non-lists (`with_items: strongswan` ->
        # item=strongswan; probed vs 2.19.11, round 5410000).
        task.loop = [with_items_scalar]
        task.loop_items = task.loop
      elsif parse_native_loop_keywords(task, task_hash)
        # Every dedicated legacy lookup keyword (with_dict:, with_nested:,
        # with_together:, with_sequence:, with_indexed_items:,
        # with_first_found:, with_fileglob:, with_file:, with_flattened:,
        # with_subelements:, with_filetree:) - see that method for the
        # per-keyword parse rules.
      elsif generic_lookup = find_generic_lookup_loop(task_hash)
        # Any remaining `with_<lookup>:` keyword (with_url:, with_lines:,
        # with_env:, ...): Ansible converts it to
        # `loop: "{{ lookup('<plugin>', <terms>, wantlist=True) }}"` with
        # the terms templated first. Store the plugin name + raw terms for
        # the executor; without this the keyword fell through as an
        # unrecognized task key and the task ran once with the loop
        # variable unbound.
        task.loop_lookup_plugin = generic_lookup[0]
        task.loop_lookup_terms = generic_lookup[1]
        task.loop_lookup_scalar = generic_lookup[2]
      end

      # loop_control.loop_var - exposes the loop item under a custom name
      # (Ansible default "item"). dev-sec os_hardening uses
      # `loop_control: { loop_var: mount }` so an include_tasks/loop drives
      # tasks that read `mount.path`, `mount.owner`, etc. The same helper
      # validates the mapping the way real ansible does at load time.
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, index)

      # Parse until / retries / delay
      # until: goes through condition_to_string, not safe_yaml_to_string:
      # Ansible accepts a LIST of until: clauses (ANDed together -
      # buluma.moodle's "Download moodle archive" uses exactly that), and
      # safe_yaml_to_string stringifies an Array as its literal Crystal
      # to_s ("[moodle_download is succeeded]"), which the ConditionalEvaluator
      # then parses as var name "[moodle_download]" - never resolvable, so
      # the until: retry loop never saw its exit condition, ran every
      # attempt, and the final (now-idempotent, changed: false) attempt's
      # result silently replaced attempt 1's real changed: true (round
      # 979035, buluma.moodle).
      task.until_condition = task_hash["until"]?.try { |v| optional_condition_to_string(v) }
      # retries:/delay: as Jinja templates (collivier.xtesting's
      # jenkins-wait wrapper does retries: "{{ ((jenkins_wait | int) / 5)
      # | int }}") are stored raw for the executor to render: turning the
      # string into a number here would silently collapse to the implicit
      # default. An int-valued string still parses here, same as a literal.
      retries_raw = task_hash["retries"]?.try { |v| safe_yaml_to_string(v) }
      task.retries = retries_raw.try(&.to_i?) || 3
      task.retries_template = retries_raw unless retries_raw.nil? || retries_raw.to_i?
      task.retries_explicit = !retries_raw.nil?
      delay_raw = task_hash["delay"]?.try { |v| safe_yaml_to_string(v) }
      # Ansible's delay field is a float (isa='float'), so a fractional
      # delay ("delay: 0.1" - the async_status poll idiom) really
      # sleeps that long; an int-only parse collapsed it to the
      # implicit 5s default via the template fallback, which burned
      # every retry in one tick (live-verified vs 2.21.6).
      task.delay = delay_raw.try(&.to_f?) || 5.0
      task.delay_template = delay_raw unless delay_raw.nil? || delay_raw.to_f?

      # Parse changed_when / failed_when
      task.changed_when = task_hash["changed_when"]?.try { |v| optional_condition_to_string(v) }
      task.failed_when = task_hash["failed_when"]?.try { |v| optional_condition_to_string(v) }

      # Parse delegate_to / run_once
      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
      task.connection = task_hash["connection"]?.try { |v| safe_yaml_to_string(v) }
      # local_action: forces the task onto the controller (Ansible
      # sets delegate_to: localhost for it), overriding any explicit
      # delegate_to: - running elsewhere defeats the directive's whole
      # point. Rides the existing delegate machinery: resolve_delegate_
      # host maps localhost to a local-connection host, and batching
      # already excludes delegate_to: tasks.
      task.delegate_to = "localhost" if is_local_action
      task.delegate_facts = parse_become_value(task_hash["delegate_facts"]?) || false
      task.run_once = parse_become_value(task_hash["run_once"]?) || false
      task.run_once_explicit = !task_hash["run_once"]?.nil?
      task.run_once_invalid = invalid_bool_keyword_text(task_hash["run_once"]?)
      task.run_once_expr = template_expression(task_hash["run_once"]?) ||
                           (task_hash["run_once"]?.nil? ? play.run_once_expr : nil)
      # any_errors_fatal: is a per-task keyword too (block/task scope
      # overrides the play's inherited value), post-validated the same way.
      task.any_errors_fatal = parse_become_value(task_hash["any_errors_fatal"]?) || false
      task.any_errors_fatal_explicit = !task_hash["any_errors_fatal"]?.nil?
      task.any_errors_fatal_invalid = invalid_bool_keyword_text(task_hash["any_errors_fatal"]?)
      task.any_errors_fatal_expr = template_expression(task_hash["any_errors_fatal"]?) ||
                                   (task_hash["any_errors_fatal"]?.nil? ? play.any_errors_fatal_expr : nil)

      # Parse async / poll
      # A literal parses to seconds right away; a template only becomes a
      # number after per-host variable resolution, which the parser can't
      # do - the raw text is kept for the executor to resolve.
      task.async_raw = task_hash["async"]?.try { |v| safe_yaml_to_string(v) }
      task.poll_raw = task_hash["poll"]?.try { |v| safe_yaml_to_string(v) }
      task.async_seconds = task.async_raw.try(&.to_i?)
      task.poll_seconds = task.poll_raw.try(&.to_i?)
    end

    # import_tasks:/include_tasks:/include_role:/include_vars:/meta: are
    # Ansible *modules*, so a playbook may spell them either bare or
    # fully qualified (`ansible.builtin.import_tasks:`). Collection-style
    # FQCN is the modern convention and some widely-used roles - notably
    # dev-sec's os_hardening - use it exclusively, so matching only the
    # bare key silently skipped every one of their imports.
    #
    # block:/rescue:/always: are deliberately absent: those are playbook
    # *keywords*, not modules, and Ansible does not accept an
    # `ansible.builtin.` prefix on them either.
    private def self.inherit_ignore_errors(block : Task) : Nil
      [block.block_tasks, block.rescue_tasks, block.always_tasks].each do |children|
        children.try &.each do |child|
          # Inherit the block's ACTUAL value and expression (not a
          # hardcoded true) so `ignore_errors: "{{ var|default(False) }}"`
          # and `ignore_errors: false` honor member failures (exphost.
          # create_user, round 5250000). A child's own ignore_errors: wins,
          # so children that wrote one are left alone.
          if child.ignore_errors_explicit?
            if block.ignore_errors_explicit? && !child.inherited_ignore_errors_set?
              child.inherited_ignore_errors = block.ignore_errors?
              child.inherited_ignore_errors_expr = block.ignore_errors_expr
              child.inherited_ignore_errors_invalid = block.ignore_errors_invalid
              child.inherited_ignore_errors_set = true
            end
          else
            child.ignore_errors = block.ignore_errors?
            child.ignore_errors_expr = block.ignore_errors_expr
            child.ignore_errors_invalid = block.ignore_errors_invalid
          end
          inherit_ignore_errors(child)
        end
      end
    end

    ROLE_INCLUDE_ACTIONS = {
      "include_role", "ansible.builtin.include_role", "ansible.legacy.include_role",
      "import_role", "ansible.builtin.import_role", "ansible.legacy.import_role",
    }

    # load_list_of_tasks refuses a role include in any handler list before
    # IncludeRole.load validates a single keyword, naming the action as
    # written (also through action:/local_action:). include_tasks: stays
    # legal there, so it is not part of the set.
    private def self.raise_role_include_handler(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      written = ROLE_INCLUDE_ACTIONS.find { |name| task_hash.has_key?(name) }
      written ||= {"action", "local_action"}.compact_map do |key|
        value = task_hash[key]?
        module_name = value.try(&.as_s?).try(&.split.first?) || value.try(&.as_h?).try(&.["module"]?).try(&.as_s?)
        module_name if module_name && ROLE_INCLUDE_ACTIONS.includes?(module_name)
      end.first?
      return unless written

      message = "Using '#{written}' as a handler is not supported."
      raise InvalidTaskAttributeError.new(message, origin_error_render(message, source_file, source_map, prefix))
    end

    private def self.directive(task_hash : Hash(YAML::Any, YAML::Any), name : String) : YAML::Any?
      task_hash[name]? || task_hash["ansible.builtin.#{name}"]? || task_hash["ansible.legacy.#{name}"]?
    end

    # with_first_found: bare list, dict terms (files: concatenated in order,
    # bare strings are candidates), or a bare unwrapped mapping as one term
    # (live-verified vs 2.21.6). Reading only the first term loses files.
    private def self.parse_first_found(yaml : YAML::Any) : Array(String)
      if list = yaml.as_a?
        return list.flat_map do |entry|
          first_found_term_candidates(entry)
        end
      end
      return first_found_term_candidates(yaml) if yaml.as_h?

      [yaml.as_s]
    end

    # One with_first_found: term's candidate files: a dict term contributes
    # its `files:` list (a paths:-only term nothing at all), anything else
    # is a candidate of its own (see #first_found_candidates).
    private def self.first_found_term_candidates(entry : YAML::Any) : Array(String)
      if hash = entry.as_h?
        files = hash["files"]? || return [] of String
        return files.as_a?.try { |a| first_found_candidates(a) } || [files.as_s]
      end
      first_found_candidates([entry])
    end

    # A non-string entry (criecm.common's `- skip: True` written inside the
    # files: list) never names a file in ansible: it matches nothing, so
    # the lookup ends in "No file was found" instead of a parse failure.
    private def self.first_found_candidates(items : Array(YAML::Any)) : Array(String)
      items.compact_map(&.as_s?)
    end

    private def self.first_found_skip?(yaml : YAML::Any) : Bool
      # The wrapper-less dict form carries its skip: like a dict term does.
      if hash = yaml.as_h?
        return hash["skip"]?.try(&.as_bool?) || false
      end
      return false unless list = yaml.as_a?
      list.any? do |entry|
        entry.as_h?.try(&.["skip"]?.try(&.as_bool?)) || false
      end
    end

    # Whether with_first_found: was given its scalar string form
    # (`with_first_found: "{{ var }}"`) rather than a list or the
    # wrapper-less dict form: only that form's single candidate renders
    # strictly (see resolve_first_found_path), so the dict spelling must
    # not inherit it.
    private def self.first_found_string_form?(yaml : YAML::Any) : Bool
      yaml.as_a?.nil? && yaml.as_h?.nil?
    end

    # A dict term's paths: applies only to that term's own files:; nil for the
    # bare-list form and for paths:-only terms (they name no files).
    private def self.parse_first_found_paths(yaml : YAML::Any) : Array(String)?
      # The wrapper-less dict form is one dict term of its own (see
      # #parse_first_found).
      if bare_term = yaml.as_h?
        return first_found_term_paths(bare_term)
      end
      return nil unless list = yaml.as_a?
      list.each do |entry|
        next unless hash = entry.as_h?
        next unless hash["files"]?
        return first_found_term_paths(hash)
      end
      nil
    end

    # The wrapper-less dict form's own paths:, under the same rule the list
    # walk above applies to its first files:-naming term: a term that names
    # no files: decides nothing, and one that names files: but no paths:
    # keeps the default search roots.
    private def self.first_found_term_paths(hash : Hash(YAML::Any, YAML::Any)) : Array(String)?
      return nil unless hash["files"]?
      paths = hash["paths"]?
      return nil unless paths
      paths.as_a?.try(&.map(&.as_s)) || [paths.as_s]
    end

    # ansible-core's reserved variable names (the Ansible module's
    # get_reserved_names, live-verified from 2.19.11's own list - the
    # `with_` PREFIX entry excluded: a vars: entry named `with_items`
    # does not warn, every exact name does). A play/task `vars:` entry
    # with one of these names emits "[WARNING]: Found variable using
    # reserved name 'X'." with an Origin block naming the var key's own
    # position - live-verified byte-for-byte vs 2.19.11 (play vars and
    # task vars both warn, at definition/compile time). `vars` itself is
    # NOT in the list: ansible's warn_if_reserved does
    # `varnames.discard('vars')` (it is added internally, so safe to
    # ignore), so a `vars:` key never warns there - a top-level `vars:`
    # in a role's vars/main.yml must stay silent too.
    RESERVED_VAR_NAMES = %w[
      action always any_errors_fatal args async async_val become become_exe
      become_flags become_method become_user block changed_when check_mode
      collections connection cycler debugger delay delegate_facts delegate_to
      dict diff environment fact_path failed_when force_handlers gather_facts
      gather_timeout handlers hosts ignore_errors ignore_unreachable joiner
      lipsum local_action lookup loop loop_control loop_with
      max_fail_percentage module_defaults name namespace no_log notify now
      omit order poll port post_tasks pre_tasks q query range register
      remote_user rescue retries roles run_once serial strategy tags tasks
      throttle timeout undef until vars_files vars_prompt when
    ]

    private def self.play_start_line(source_map : YamlSourceMap?, index : Int32) : Int32
      source_map.try(&.at?(index.to_s)).try(&.[0]) || 1
    end

    record SourceLines, mtime : Time, size : Int64, lines : Array(String)
    @@source_lines = Hash(String, SourceLines).new
    SOURCE_LINES_MUTEX = Mutex.new

    # Cached per file, validated by mtime and size so a tasks file rewritten
    # mid-run (a template: that generates one before an include_tasks:) is
    # re-read; the mutex covers the runtime include_tasks parse path, which
    # can run inside concurrent per-host fibers.
    private def self.source_lines(path : String) : Array(String)?
      info = File.info(path) rescue return nil
      SOURCE_LINES_MUTEX.synchronize do
        cached = @@source_lines[path]?
        return cached.lines if cached && cached.mtime == info.modification_time && cached.size == info.size
        lines = File.read_lines(path) rescue return nil
        @@source_lines[path] = SourceLines.new(info.modification_time, info.size, lines)
        lines
      end
    end

    # Real 2.19.11 (live-verified) warns at LOAD for every mapping-form legacy
    # action:/local_action:, Origin at the mapping's first key, directive as
    # written. Deduped per origin; no position omits only the Origin block.
    @@action_mapping_deprecations = Set(String).new
    ACTION_DEPRECATION_MUTEX = Mutex.new

    # The hand-rolled Origin excerpt both mapping-action deprecation
    # warnings printed (issue #3285): "Origin: <abs>:<line>:<col>", a
    # blank line, up to two preceding lines plus the target line
    # (120-col truncation), the caret line, and a trailing blank line.
    # Returns "" when the position cannot be shown, matching the old
    # inline guards exactly.
    private def self.deprecation_origin_excerpt(source_file : String?, lines : Array(String)?, pos : YamlSourceMap::Pos?) : String
      return "" unless source_file && pos && (ls = lines)
      line = pos[0]
      return "" unless line > 0
      col = pos[1]
      String.build do |io|
        io << "Origin: " << File.expand_path(source_file) << ":" << line << ":" << col << "\n"
        io << "\n"
        label_width = line.to_s.size
        max_src_line_len = 120 - label_width - 1
        start_idx = Math.max(0, (line - 1) - 2)
        (start_idx..(line - 1)).each do |idx|
          src = ls[idx].chomp.gsub('\t', ' ')
          src = src.size > max_src_line_len ? src[0...max_src_line_len - 3] + "..." : src
          io << (idx + 1).to_s.rjust(label_width) << (src.empty? ? "" : " ") << src << "\n"
        end
        io << " " * label_width << " " << " " * (col - 1) << "^ column " << col << "\n"
        io << "\n"
      end
    end

    private def self.warn_action_mapping_deprecation(source_file : String?, source_map : YamlSourceMap?, prefix : String, directive_key : String) : Nil
      # DEPRECATION_WARNINGS off silences load-time deprecations too
      # (Display.deprecated drives every one of them).
      return unless Krikri::DeprecationHint.enabled?
      text = String.build do |io|
        io << "[DEPRECATION WARNING]: Using a mapping for `action` is deprecated. This feature will be removed from ansible-core version 2.23.\n"
        pos = source_map.try(&.at?("#{prefix}/#{directive_key}"))
        io << deprecation_origin_excerpt(source_file, source_file.try { |path| File.file?(path) ? source_lines(path) : nil }, pos)
        io << "Use a string value for `action`.\n"
        io << "\n"
      end
      # The runtime include_tasks parse path runs inside concurrent
      # per-host fibers, so the dedup set needs the same mutex treatment
      # as the source-line cache above.
      ACTION_DEPRECATION_MUTEX.synchronize do
        return if @@action_mapping_deprecations.includes?(text)
        @@action_mapping_deprecations << text
        Krikri::DeprecationHint.print_hint_once
      end
      STDERR.puts text
    end

    # Legacy k=v merge deprecation (mod_args, live-verified vs 2.19.11, #792):
    # free-form string module beside any args: warns at load; keys are parse_kv's
    # minus _raw_params (command family: only the 8 specials). Origin at the
    # value token. action: directives never warn. Deduped by full text.
    @@legacy_kv_merge_deprecations = Set(String).new
    LEGACY_KV_MERGE_DEPRECATION_MUTEX = Mutex.new

    private def self.warn_legacy_kv_args_deprecation(source_file : String?, source_map : YamlSourceMap?, prefix : String, module_name : String, module_params : YAML::Any?, has_args_keyword : Bool) : Nil
      return unless has_args_keyword
      return unless (mp = module_params) && (s = mp.as_s?)

      # The k=v keys real's parse_kv would keep, rebuilt from the same
      # primitives parse_inline_kv_params uses (its stripped-key result
      # cannot express parse_kv's check on the UNSTRIPPED key text:
      # `chdir =/x` tokenizes as separate `chdir`/`=` tokens and never
      # becomes a key, and the pos>0 floor rejects a token that is only
      # `=`). Escaped `\=` tokens keep raw_params status (no key), the
      # same escaped-equals fallback parse_kv applies.
      keys = Array(String).new
      split_shell_like(strip_line_continuation_tokens(s)).each do |token, _|
        decoded = decode_kv_escapes(token)
        eq = find_unescaped_kv_separator(decoded)
        next if eq.nil?
        dchars = decoded.chars
        raw_key = dchars[0, eq].join
        # check_raw=True (the free-form command family) only promotes
        # the command specials to options; every other token stays
        # command text and never names a key.
        next if RAW_COMMAND_MODULES.includes?(module_name) && !PARSE_KV_COMMAND_SPECIALS.includes?(raw_key)
        keys << raw_key.strip
      end
      return if keys.empty?
      # Duplicates collapse like parse_kv's options dict (last value
      # wins, one key in the set) before the sorted repr join.
      kv_args = keys.uniq.sort!.map { |key| "'#{key}'" }.join(", ")

      # DEPRECATION_WARNINGS off silences load-time deprecations too
      # (Display.deprecated drives every one of them).
      return unless Krikri::DeprecationHint.enabled?
      text = String.build do |io|
        io << "[DEPRECATION WARNING]: Merging legacy k=v args (" << kv_args << ") into task args. This feature will be removed from ansible-core version 2.23.\n"
        pos = source_map.try(&.at?(prefix))
        io << deprecation_origin_excerpt(source_file, source_file.try { |path| File.file?(path) ? source_lines(path) : nil }, pos)
        io << "Include all task args in the task `args` mapping.\n"
        io << "\n"
      end
      # The runtime include_tasks parse path runs inside concurrent
      # per-host fibers, so the dedup set needs the same mutex treatment
      # as the action-mapping one above.
      LEGACY_KV_MERGE_DEPRECATION_MUTEX.synchronize do
        return if @@legacy_kv_merge_deprecations.includes?(text)
        @@legacy_kv_merge_deprecations << text
        Krikri::DeprecationHint.print_hint_once
      end
      STDERR.puts text
    end

    # The single output path for every reserved-name / reserved-tagname
    # warning printed at load or at a run-time vars-apply point: one
    # STDERR.print of the fully rendered block, outside every collector
    # and dedup lock. Task deferral is NOT an output path: a task's
    # parked text is handed to the executor untouched and the executor
    # prints it (see Task#pending_reserved_warning) - this method is
    # only for text that is printed now.
    def self.print_reserved_warning(text : String) : Nil
      STDERR.print text
    end

    # ansible-core emits the reserved-name warning from
    # VariableManager.get_vars, i.e. only once a task actually executes -
    # a load refused before the first task (e.g. a removed bare `include:`)
    # shows no reserved-name warning (live-verified vs 2.19.11, issue
    # #634). While a load is in flight its warnings are buffered per
    # scope: a successful load flushes them (nested loads append into the
    # enclosing scope), a refused load discards them.
    def self.collecting_reserved_warnings(&)
      collector = warning_collector
      collector.buffers.push("")
      begin
        result = yield
      rescue ex
        collector.buffers.pop
        # A refused outermost parse never reaches the CLI drain, so its
        # notices would leak into the next parse on this fiber: discard
        # them with the scope. A refused NESTED parse keeps the outer
        # scope's notices (its caller may yet succeed and drain them).
        collector.notices.clear if collector.buffers.empty?
        release_warning_collector_if_idle
        raise ex
      end
      text = collector.buffers.pop
      if collector.buffers.empty?
        print_reserved_warning(text) unless text.empty?
      else
        collector.buffers[-1] += text
      end
      release_warning_collector_if_idle
      result
    end

    # ansible's load_list_of_tasks calls VariableManager.get_vars for every
    # include_tasks:/import_tasks:/import_role: statement while it is being
    # loaded (helpers.py), so that statement's reserved-name vars warn
    # before the play starts - and still warn when an earlier failure means
    # it is never reached (live-verified vs 2.21.6, issue #1594). These are
    # not buffered: a load a later task refuses still prints the warnings
    # load_list_of_tasks already emitted. Deduped on the whole rendered
    # block, like Display's own warning dedupe, for a role the loader parses
    # more than once. include_role: is absent on purpose - real only calls
    # get_vars for it when the statement runs, not at load.
    private def self.warn_reserved_vars(keys : Array(String), source_file : String?, from_line : Int32, task : Task? = nil, immediate : Bool = false) : Nil
      return unless sf = source_file
      # Runs once per parsed task: the key check comes before any
      # filesystem work, so tasks without a reserved-name var (the
      # overwhelming majority) never touch the playbook file.
      return unless keys.any? { |key| RESERVED_VAR_NAMES.includes?(key) }
      return unless File.file?(sf)
      lines = source_lines(sf) || return
      keys.each do |key|
        next unless RESERVED_VAR_NAMES.includes?(key)
        found = locate_reserved_key(lines, key, from_line)
        next unless found
        emit_reserved_warning(key, sf, lines, found, task, immediate)
      end
    end

    # Shared emit for every task-parse-path reserved-name warning: the
    # Origin block already ends in a newline, so one more gives the blank
    # line ansible prints after it.
    private def self.emit_reserved_warning(key : String, source_file : String, lines : Array(String), found : Tuple(Int32, Int32), task : Task? = nil, immediate : Bool = false) : Nil
      text = "[WARNING]: Found variable using reserved name '#{key}'.\n" \
             "#{reserved_origin_block(source_file, lines, found[0], found[1])}\n"
      # A task-level scan defers onto the Task object instead: ansible
      # only reaches VariableManager.get_vars when the task actually
      # runs, so a play aborted before it must stay silent (issue #473).
      if task
        task.pending_reserved_warning = "#{task.pending_reserved_warning}#{text}"
        return
      end
      if immediate
        return unless WarningCollector.dedup_add?(@@warning_dedup_immediate, @@warning_dedup_mutex, text)
        print_reserved_warning(text)
        return
      end
      buffers = current_warning_collector.try(&.buffers)
      if buffers.nil? || buffers.empty?
        print_reserved_warning(text)
      else
        buffers[-1] += text
      end
    end

    # The tag words ansible-core treats as reserved (Taggable._RESERVED);
    # every parsed object carrying one in its `tags:` warns.
    RESERVED_TAG_NAMES = {"tagged", "all", "untagged"}

    # ansible-core's Taggable._load_tags warns whenever the tags it just
    # loaded name a reserved word. The Origin points at the tags VALUE
    # node, not the key: the opening bracket of a flow list, the first
    # item's line for a block list, the scalar itself otherwise
    # (live-verified vs 2.21.6). A scalar is comma-split first, exactly
    # as _load_tags splits it, so `tags: "all, foo"` warns for 'all'.
    # When two or more reserved words appear, real's own list comes from
    # a Python set (process-randomized order), so document order is used
    # here instead - the only order that stays reproducible.
    # *prefix* is the tags VALUE node's source-map path.
    def self.warn_reserved_tagnames(tags_yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless sf = source_file
      return unless source_map && File.file?(sf)

      names = if list = tags_yaml.as_a?
                list.map { |entry| safe_yaml_to_string(entry) }
              else
                safe_yaml_to_string(tags_yaml).split(',').map(&.strip)
              end
      pos = source_map.at?(prefix) || return
      emit_reserved_tagnames(names, sf, pos)
    end

    # The already-flattened form, for tags whose value was located earlier:
    # an include-family `apply: {tags:}` mapping is loaded by real only
    # when the include actually runs (its implicit apply-Block is built at
    # execution time), so its warning prints then, not at playbook load.
    def self.emit_reserved_tagnames(tags : Array(String), source_file : String?, pos : {Int32, Int32}?) : Nil
      return unless sf = source_file
      return unless pos && File.file?(sf)

      found = tags.uniq.select { |tag| RESERVED_TAG_NAMES.includes?(tag) }
      return if found.empty?

      text = "[WARNING]: Found reserved tagnames in tags: [#{found.map { |tag| "'#{tag}'" }.join(", ")}], we do not recommend doing this as it might give unexpected results\n" \
             "#{ErrorBlock.origin_context(File.expand_path(sf), pos[0], pos[1])}\n\n"
      # Display's own warning dedupe keys on the whole formatted block, so
      # the same tags position parsed twice (a role loaded again at run
      # time by an include_role:) prints once.
      return unless WarningCollector.dedup_add?(@@warning_dedup_tags, @@warning_dedup_mutex, text)
      print_reserved_warning(text)
    end

    # ansible-core 2.19 warns for a task's `register:` name too (issue
    # #469) - same text, Origin pointing at the register VALUE token.
    private def self.warn_reserved_register(register : String?, source_file : String?, from_line : Int32, task : Task? = nil) : Nil
      return unless register && RESERVED_VAR_NAMES.includes?(register)
      return unless sf = source_file
      return unless File.file?(sf)
      lines = source_lines(sf) || return
      found = locate_reserved_register(lines, from_line)
      return unless found
      emit_reserved_warning(register, sf, lines, found, task)
    end

    # A reserved-key scan stops at the next task/section entry ("- " at
    # column 0-ish) so a later, unrelated same-named key never steals the
    # position.
    private def self.task_entry_boundary?(line : String, idx : Int32, from_line : Int32) : Bool
      idx > (from_line - 1) && !line.strip.empty? &&
        line.strip.starts_with?("- ") && line.size - line.lstrip.size < 4
    end

    private def self.locate_reserved_register(lines : Array(String), from_line : Int32) : Tuple(Int32, Int32)?
      ((from_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        if m = line.match(/^(\s*)register:(\s*)(\S)/)
          return {idx, m[1].size + "register:".size + m[2].size + 1}
        end
      end
      nil
    end

    # The var key's own line: the first `key:` after *from_line* (1-based),
    # stopping at the next task/section entry ("- " at column 0-ish) so a
    # later, unrelated same-named var never steals the position.
    private def self.locate_reserved_key(lines : Array(String), key : String, from_line : Int32) : Tuple(Int32, Int32)?
      needle = /^(\s*)#{Regex.escape(key)}:\s*(\S|$)/
      # A same-named module/task key (`include_role: name: x`) precedes the
      # `vars:` entry; ansible's Origin points at the vars entry, so the
      # scan starts at the task's `vars:` line when there is one.
      start = from_line - 1
      ((from_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        if line =~ /^\s*(- )?vars:\s*$/
          start = idx + 1
          break
        end
      end
      (start...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        if (m = line.match(needle)) && (line.size - line.lstrip.size) >= 4
          return {idx, m[1].size + 1}
        end
      end
      nil
    end

    # Top-level (column-1) variant for role defaults/vars files: a role
    # vars file's keys sit at indent 0, so locate_reserved_key's
    # indent >= 4 requirement never matches them - and the Origin column
    # is simply indent + 1 = 1. First `key:` at column 1 wins, matching
    # the top-level mapping the vars loader actually reads.
    private def self.locate_reserved_toplevel_key(lines : Array(String), key : String) : Tuple(Int32, Int32)?
      needle = /^(#{Regex.escape(key)}):\s*(\S|$)/
      lines.each_with_index do |line, idx|
        return {idx, 1} if line.match(needle)
      end
      nil
    end

    # Reserved-name warnings for top-level keys of role vars files, at role LOAD
    # (live-verified vs 2.19.11; before the PLAY banner for play roles). Deduped
    # per file+key, and per role load only from the first file defining the key
    # (issue #397 earliest Origin wins). Public: RoleLoader owns the parse.
    def self.warn_reserved_toplevel_vars(path : String, keys : Array(String), role_warned : Set(String)? = nil) : Nil
      return unless keys.any? { |key| RESERVED_VAR_NAMES.includes?(key) }
      return unless File.file?(path)
      lines = source_lines(path) || return
      keys.each do |key|
        next unless RESERVED_VAR_NAMES.includes?(key)
        found = locate_reserved_toplevel_key(lines, key)
        next unless found
        dedup_key = File.expand_path(path) + ":" + key
        guard = -> {
          if role_warned.try(&.includes?(key))
            false
          else
            role_warned.try(&.<< key)
            true
          end
        }
        next unless WarningCollector.dedup_add?(@@warning_dedup_toplevel, @@warning_dedup_mutex, dedup_key, guard)
        print_reserved_warning("[WARNING]: Found variable using reserved name '#{key}'.\n" \
                               "#{reserved_origin_block(path, lines, found[0], found[1])}\n")
      end
    end

    # Ansible's vars manager reads a whole vars_files entry while
    # finalizing the play, BEFORE any PLAY output. An entry it cannot read
    # as a file (a directory, an unreadable path) is an AnsibleParserError
    # with no Origin block - parser-error rc=4, refusing the whole run
    # (see VarsFilesUnreadableError) - and a vault-armored one no supplied
    # secret can open refuses it too (rc=1, "Invalid vars_files file
    # '<path>': ...") rather than leaving every name it defines undefined,
    # which is what silently parsing the ciphertext as a YAML string used
    # to do (issue #1462). A fact-templated path cannot be resolved here;
    # TaskExecutor's runtime loader raises the vault error for it.
    def self.check_vars_file_load(path : String) : Nil
      text = begin
        File.read(path)
      rescue ex : IO::Error
        raise VarsFilesUnreadableError.new(path, ex)
      end
      plaintext = if Vault.encrypted?(text)
                    begin
                      Vault.maybe_decrypt(text)
                    rescue ex : Vault::Error
                      raise VarsFilesVaultError.new(path, Vault.decrypt_failure_message(ex))
                    end
                  else
                    text
                  end
      check_vars_file_contents(path, plaintext)
      nil
    end

    # ansible-core's vars manager validates a vars_files entry's shape
    # while finalizing the play: a mapping, or a list whose EVERY item
    # is a mapping (an empty/null document is an empty mapping).
    # Anything else refuses the run with InvalidVarsFileError. The
    # runtime loader (TaskExecutor#load_vars_files) applies the same
    # check to paths it resolves per host.
    def self.check_vars_file_contents(path : String, text : String) : Nil
      parsed = begin
        YAML.parse(text)
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(path, text, ex)
      end
      check_vars_file_node(path, parsed, text)
      nil
    end

    # The shape check proper, over an already-parsed document. A list
    # item that is not a mapping refuses at THAT item's position.
    def self.check_vars_file_node(path : String, node : YAML::Any, text : String) : Nil
      raw = node.raw
      return if raw.nil? || raw.is_a?(Hash)
      if items = node.as_a?
        return if items.all? { |item| item.raw.nil? || item.raw.is_a?(Hash) }
        bad_index = items.index { |item| !(item.raw.nil? || item.raw.is_a?(Hash)) }
        return if bad_index.nil?
        bad = items[bad_index]
        raise InvalidVarsFileError.new(invalid_vars_file_render(path, bad, text, bad_index))
      end
      raise InvalidVarsFileError.new(invalid_vars_file_render(path, node, text))
    end

    private def self.invalid_vars_file_render(path : String, node : YAML::Any, text : String, item_index : Int32? = nil) : String
      message = "Invalid variable file contents."
      raw = node.raw
      if raw.is_a?(Bool)
        return "[ERROR]: #{message}\n#{unknown_bool_origin(raw)}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
      end
      if raw.is_a?(Int64) || raw.is_a?(Float64)
        return "[ERROR]: #{message}\nOrigin: #{File.expand_path(path)}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
      end
      if pos = vars_file_node_pos(text, node, item_index)
        return "[ERROR]: #{message}\n#{ErrorBlock.origin_context(File.expand_path(path), pos[0], pos[1])}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
      end
      "[ERROR]: #{message}\nOrigin: #{File.expand_path(path)}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
    end

    # The (line, column) of *node*'s start mark in *text*, from a fresh
    # source-map scan. A JSON document parses as JSON first in
    # ansible's loader, so its nodes carry no position - the caller
    # falls back to the file-level Origin then.
    private def self.vars_file_node_pos(text : String, node : YAML::Any, item_index : Int32? = nil) : YamlSourceMap::Pos?
      return nil if json_source_without_positions_text?(text)
      map = YamlSourceMap.scan(text)
      return map.at?(item_index.to_s) if item_index
      map.at?("")
    end

    private def self.json_source_without_positions_text?(text : String) : Bool
      parsed = JSON.parse(text) rescue nil
      !parsed.nil?
    end

    # Load-time vars for static-import paths (get_vars at load): playbook_dir, role
    # defaults, play vars/vars_files, role exports. Statement vars:/extra-vars
    # layer on in try_parse_import_tasks; facts/inventory deliberately absent.
    def self.parse_time_vars(play : Play, playbook_dir : String?, role_defaults : Hash(String, JSON::Any)? = nil) : Hash(String, JSON::Any)
      vars = Hash(String, JSON::Any).new
      vars["playbook_dir"] = JSON::Any.new(File.expand_path(playbook_dir)) if playbook_dir
      vars["ansible_play_name"] = JSON::Any.new(play.name)
      # Lowest to highest, following VariableManager.get_vars: magic,
      # play.roles defaults, the task role's own defaults, play vars,
      # vars_files, then play-wide role exports.
      play.all_role_defaults.each { |key, value| vars[key] = value }
      role_defaults.try(&.each { |key, value| vars[key] = value })
      play.vars.each { |key, value| vars[key] = value }
      load_play_vars_files_into(vars, play, playbook_dir)
      play.all_role_vars.each { |key, value| vars[key] = value }
      vars
    end

    # vars_files: candidates in path_dwim_relative_stack order: <dir>/vars/<entry>
    # BEFORE <dir>/<entry> (issue #2796); skipped when entry starts vars/;
    # absolute/~/ entries bypass. Every caller must agree on this list.
    def self.vars_files_candidate_paths(rendered : String, dir : String) : Array(String)
      return [File.expand_path(rendered)] if rendered.starts_with?("/") || rendered.starts_with?("~")
      paths = [] of String
      paths << File.expand_path(File.join("vars", rendered), dir) unless rendered.split('/')[0] == "vars"
      paths << File.expand_path(rendered, dir)
      paths
    end

    # Loads the play's vars_files contents into *vars*, in ansible's
    # per-item first-existing-wins order. Each path is templated against
    # what is known so far plus extra-vars and magic (VariableManager
    # does exactly that for a vars_files entry), and an unreadable or
    # fact-dependent entry is skipped: the runtime loader reports it.
    private def self.load_play_vars_files_into(vars : Hash(String, JSON::Any), play : Play, playbook_dir : String?) : Nil
      dir = playbook_dir ? File.expand_path(playbook_dir) : Dir.current
      play.vars_files.each do |candidates|
        candidates.each do |candidate|
          temp = vars.dup
          RunOptions.extra_vars.each { |key, value| temp[key] = value }
          rendered = begin
            VarSubstitutor.new(vars: temp).substitute(candidate)
          rescue
            candidate
          end
          next if rendered.includes?("{{")
          found = vars_files_candidate_paths(rendered, dir).find { |path| File.file?(path) }
          next unless found
          RoleLoader.load_vars_file(found).each { |key, value| vars[key] = value }
          break
        end
      end
    end

    # A mapping YAML node as the JSON-ish variable values the parser
    # threads around (the same conversion import_tasks: vars: uses).
    private def self.yaml_vars_hash(yaml : YAML::Any?) : Hash(String, JSON::Any)
      result = Hash(String, JSON::Any).new
      if hash = yaml.try(&.as_h?)
        hash.each { |key, value| result[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true)) }
      end
      result
    end

    # Every vars_files candidate resolvable from the play's own vars, in
    # ansible's first-existing-wins order. See check_vars_file_load. The
    # search is existence-only, as DataLoader.path_dwim_relative_stack's
    # os.path.exists is: a directory candidate wins and then fails the
    # read, where skipping non-files here let the play run on.
    private def self.check_play_vars_files(play : Play, playbook_dir : String) : Nil
      substitutor = VarSubstitutor.new(vars: play.vars)
      play.vars_files.each do |candidates|
        candidates.each do |candidate|
          rendered = begin
            substitutor.substitute(candidate)
          rescue
            candidate
          end
          next if rendered.includes?("{{")
          path = vars_files_candidate_paths(rendered, playbook_dir).find { |candidate_path| File.exists?(candidate_path) }
          next unless path
          check_vars_file_load(path)
          break
        end
      end
    end

    # Same warning for one play vars_files file, keyed off a parse of the
    # file itself (the caller only has a candidate path). Tolerant like
    # the runtime vars_files loader: a missing or unparseable file stays
    # silent - ansible-playbook does not abort for a vars_files entry it
    # cannot use either.
    def self.warn_reserved_toplevel_vars_file(path : String) : Nil
      return unless File.file?(path)
      begin
        keys = YAML.parse(File.read(path)).as_h?.try(&.keys.map(&.to_s))
      rescue IO::Error | YAML::ParseException
        # Silenced, as the old bare rescue silenced them all: File.read
        # raises IO::Error for a directory (read: Is a directory) and its
        # subclasses File::AccessDeniedError (a permission error) and
        # File::NotFoundError (the file vanished between the File.file?
        # check and the read); YAML.parse raises YAML::ParseException for
        # bad YAML and for invalid UTF-8 bytes. A vault-encrypted file
        # reaches neither: it parses as a plain scalar string, so as_h?
        # above is nil and the file simply stays silent below.
        return nil
      end
      return unless keys
      warn_reserved_toplevel_vars(path, keys)
    end

    # include_vars name: warning: only the name: value is a variable name (truthy
    # string), warned at the vars-apply point (issue #3003), Origin at the name:
    # value token (live-verified vs 2.21.6). Deduped on the formatted block.
    def self.warn_reserved_include_vars_name(source_file : String?, from_line : Int32, name : String) : Nil
      return unless RESERVED_VAR_NAMES.includes?(name)
      return unless sf = source_file
      return unless File.file?(sf)
      lines = source_lines(sf) || return
      found = locate_include_vars_name_value(lines, from_line, name) || return
      emit_reserved_warning(name, sf, lines, found, nil, true)
    end

    # The `name:` argument's own VALUE token within its task's lines - the
    # tag source ansible reports the warning at. The task's own `- name:`
    # opens the mapping with the same key at a shallower column, so the
    # DEEPEST `name:` whose value text matches wins (the argument sits
    # nested under `include_vars:`, in block or flow form). Best-effort like
    # every locator here: an unlocatable value warns nothing rather than
    # mislabeling the Origin.
    private def self.locate_include_vars_name_value(lines : Array(String), from_line : Int32, name : String) : Tuple(Int32, Int32)?
      best : Tuple(Int32, Int32)? = nil
      best_col = -1
      ((from_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        search = 0
        while (at = line.index("name:", search))
          search = at + "name:".size
          prefix = at > 0 ? line[0...at].rstrip : ""
          # Only a mapping key: nothing before it but whitespace (the
          # nested block form) or a flow-mapping separator (`{`/`,`); a
          # task's own `- name:` title line is never the argument.
          next unless prefix.empty? || prefix.ends_with?('{') || prefix.ends_with?(',')
          value_start = at + "name:".size
          while value_start < line.size && line[value_start] == ' '
            value_start += 1
          end
          next if value_start >= line.size
          value_end = line.size
          if prefix.ends_with?('{') || prefix.ends_with?(',')
            if stop = line.index(/[,\}]/, value_start)
              value_end = stop
            end
          end
          value_text = line[value_start...value_end].strip
          unquoted = value_text
          if unquoted.size >= 2 &&
             ((unquoted.starts_with?('"') && unquoted.ends_with?('"')) ||
             (unquoted.starts_with?('\'') && unquoted.ends_with?('\'')))
            unquoted = unquoted[1..-2]
          end
          next unless unquoted == name
          if value_start + 1 > best_col
            best_col = value_start + 1
            best = {idx, value_start + 1}
          end
        end
      end
      best
    end

    # A third-party strategy plugin named *name*, when one of Ansible's
    # loader paths carries it: the playbook-adjacent `strategy_plugins/`
    # directory comes first, then ANSIBLE_STRATEGY_PLUGINS (which
    # REPLACES the configured defaults) or ANSIBLE_HOME's and the
    # system-wide `plugins/strategy/`. A Python strategy plugin is
    # control-plane code driving Ansible's own iterator, which this
    # engine cannot execute, so finding one is what makes the play stop
    # at startup unless the retry fallback was opted into (issue #1657);
    # the playbook-adjacent `plugins/strategy/` directory is NOT a
    # loader path (live-verified path order vs ansible-core 2.21.6,
    # issue #1439).
    private def self.strategy_plugin_source(name : String, playbook_dir : String) : String?
      roots = [File.join(playbook_dir, "strategy_plugins")]
      roots.concat(PythonFilterRunner.configured_roots("strategy", "ANSIBLE_STRATEGY_PLUGINS"))
      roots.each do |root|
        candidate = File.join(root, "#{name}.py")
        return candidate if File.file?(candidate)
      end
      nil
    end

    # Non-builtin strategies are deprecated at load, then RUN by real - this engine
    # refuses them at startup (#1657) unless StrategyRetryFallback opts into the
    # degraded linear run (#1542), which adds no line beyond real's pair.
    STRATEGY_PLUGIN_DEPRECATION_MUTEX = Mutex.new
    @@strategy_plugin_deprecation_printed = false

    private def self.warn_third_party_strategy_deprecation : Nil
      return unless Krikri::DeprecationHint.enabled?
      STRATEGY_PLUGIN_DEPRECATION_MUTEX.synchronize do
        next if @@strategy_plugin_deprecation_printed
        @@strategy_plugin_deprecation_printed = true
        DeprecationHint.print_hint_once
        STDERR.puts "[DEPRECATION WARNING]: Use of strategy plugins not included in ansible.builtin are deprecated and do not carry any backwards compatibility guarantees. No alternative for third party strategy plugins is currently planned. This feature will be removed from ansible-core in a future release."
      end
    end

    # Same ansible-core 2.19 SourceContext format as
    # _internal/_errors/_error_utils.py's from_origin (the task-failure
    # Origin blocks in error_block.cr are this same algorithm): the caret
    # is drawn against the ORIGINAL column of a line ansible may itself
    # have cut down, so it is omitted whenever the column falls past what
    # is actually printed, and when the caret's own label would overrun
    # the 120-column budget the text leads and the caret trails the end.
    private def self.reserved_origin_block(path : String, lines : Array(String), line_num : Int, column : Int) : String
      # ErrorBlock.origin_context re-reads the file; the callers already
      # hold its lines, but for every regular file the rendered block is
      # identical (same 120-col truncation and caret logic, verified
      # against error_block.cr's annotated_source_lines) apart from the
      # trailing newline this form always carried.
      "#{ErrorBlock.origin_context(File.expand_path(path), line_num + 1, column)}\n"
    end

    # ansible-core 2.19's loader refuses at LOAD time (rc=4, on STDERR,
    # with the same Origin block shape as every other YAML error) any
    # file where an unquoted template parses as a collection used AS a
    # mapping key - `owner: {{ x }}` is a flow mapping whose KEY is a
    # flow mapping. Every other YAML error here comes from libyaml; this
    # one doesn't (libyaml accepts the file), so the position comes from
    # the source map's collection-key detection instead of a
    # ParseException. Callers run it wherever YAML text is about to be
    # parsed (playbook, role files, static imports), the way Ansible's
    # single DataLoader path covers all of them.
    def self.check_template_quoting(path : String, content : String) : Nil
      return unless (pos = YamlSourceMap.scan(content).collection_key_pos)
      raise YamlSyntaxError.new(path, content, pos[0], pos[1], YamlSyntaxError::QUOTING_MESSAGE)
    end

    # ansible-core's load_list_of_tasks warns (plain, uncolored) when a
    # statically imported file parses to nothing, naming the resolved path.
    def self.warn_empty_import(path : String, io : IO = STDERR) : Nil
      io << "[WARNING]: file #{path} is empty and had no tasks to include\n"
    end

    # ansible-core 2.19 (constructor.py construct_mapping) prints, at LOAD
    # time and before any PLAY output, one warning per duplicate
    # mapping-key occurrence, with the Origin at the DUPLICATE (second)
    # key's own position and the help_text line after the excerpt:
    #   [WARNING]: Found duplicate mapping key 'bookworm'.
    #   Origin: /abs/path/pb.yml:6:7
    #   <up to two preceding source lines + the duplicate key's line>
    #        ^ column 7
    #   Using last defined value only.
    # The warning is cosmetic - the last value still wins. Public because
    # role_loader warns the same way for the vars/task files it loads
    # through the same YamlSourceMap scan. *io* exists for tests.
    def self.warn_duplicate_map_keys(path : String, source_map : YamlSourceMap, io : IO = STDERR) : Nil
      return if source_map.duplicate_keys.empty?
      return unless File.file?(path)
      lines = source_lines(path) || return
      source_map.duplicate_keys.each do |key, line, col|
        io << "[WARNING]: Found duplicate mapping key '#{key}'.\n"
        io << reserved_origin_block(path, lines, line - 1, col)
        io << "\nUsing last defined value only.\n\n"
      end
    end

    # Base._validate_attributes' refusal for a `with_<name>:` key naming no
    # lookup real's loader can resolve: Task.preprocess_data leaves the key
    # in the task data, so the playbook dies at LOAD time (rc=4, Origin at
    # the key, plus the invalid_task_attribute_failed hint) instead of the
    # key reaching the executor as a lookup loop (issue #2800: with_groups:
    # and with_hostvars: are variables, never plugins, and real fails them
    # here before any play banner).
    private def self.validate_loop_keywords(task_hash : Hash(YAML::Any, YAML::Any), kind : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      task_hash.each_key do |key|
        name = key.as_s?
        next unless name && name.starts_with?("with_")
        next if registered_loop_lookup?(name)
        message = invalid_attribute_message(name, kind)
        render = include_attribute_render(name, kind, source_file, source_map, task_source_prefix(source_prefix, source_index)) ||
                 origin_error_render_at(message, nil, nil, nil)
        raise InvalidTaskAttributeError.new(message, render)
      end
    end

    # An empty listen: names no topic (real runs such a handler); any other
    # non-str shape was refused by validate_listen_attribute.
    private def self.apply_listen(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Nil
      return unless listen_yaml = task_hash["listen"]?
      return if listen_yaml.raw.nil?
      task.listen = listen_yaml.as_a?.try(&.map(&.as_s)) || [listen_yaml.as_s]
    end

    # `listen:` is a Handler-only FieldAttribute (Task.FieldAttributes has no
    # `listen`; Handler adds it), so Base._validate_attributes refuses it
    # on a plain task and on static import_tasks:/import_role: (TaskInclude
    # and IncludeRole carry no `listen` either) at load time with the
    # invalid_task_attribute_failed hint and the Origin at the key
    # (live-verified vs 2.21.6, issue #2924). Handler and HandlerTaskInclude
    # keep the key; Block and the dynamic include family have their own
    # class-named refusals.
    private def self.validate_listen_attribute(task_hash : Hash(YAML::Any, YAML::Any), kind : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      case kind
      when "Task", "TaskInclude", "IncludeRole"
      else
        validate_str_list_keyword("listen", task_hash, source_file, source_map, task_source_prefix(source_prefix, source_index))
        return
      end
      return unless task_hash.has_key?("listen")
      message = invalid_attribute_message("listen", kind)
      render = include_attribute_render("listen", kind, source_file, source_map, task_source_prefix(source_prefix, source_index)) ||
               origin_error_render_at(message, nil, nil, nil)
      raise InvalidTaskAttributeError.new(message, render)
    end

    private def self.parse_common_task_attributes(task : Task, task_hash : Hash(YAML::Any, YAML::Any), play : Play? = nil, vars_kind : String = "Task", source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0) : Nil
      validate_loop_keywords(task_hash, vars_kind, source_file, source_map, source_prefix, source_index)
      validate_listen_attribute(task_hash, vars_kind, source_file, source_map, source_prefix, source_index)
      task.when_condition = task_hash["when"]?.try { |v| optional_condition_to_string(v) }
      task.when_condition_list = task_hash["when"]?.try { |v| condition_to_list(v) }
      task.non_string_when_clauses = task_hash["when"]?.try { |v| non_string_condition_clauses(v) }
      task.non_string_when_clause_set = Set(String).new(task.non_string_when_clauses || [] of String)
      # A templated ignore_errors: keeps its parse-time guess in
      # task.ignore_errors (see parse_ignore_errors below) AND its raw
      # expression here, so the executor can re-resolve it at runtime -
      # the guess's default-true-for-templates heuristic is exactly
      # backwards for the idiom's dominant real-world form
      # (`ignore_errors: "{{ ansible_check_mode }}"` = ignore only in
      # check mode): on a normal run it made every failure on such a
      # task silently ignored, the host never halted, and the play
      # kept running on a host Ansible had already stopped
      # (dj-wasabi.telegraf round 76017: the telegraf=1.18.2-1 install
      # correctly FAILED on both engines, krikri just ignored it and
      # only died two tasks later on the missing /etc/telegraf).
      task.ignore_errors = parse_ignore_errors(task_hash["ignore_errors"]?)
      task.ignore_errors_explicit = !task_hash["ignore_errors"]?.nil?
      task.ignore_errors_expr = template_expression(task_hash["ignore_errors"]?)
      task.ignore_errors_invalid = invalid_bool_keyword_repr(task_hash["ignore_errors"]?)
      task.no_log = parse_become_value(task_hash["no_log"]?) || false
      task.no_log_expr = template_expression(task_hash["no_log"]?)
      task.no_log_raw_truthy = raw_python_truthy?(task_hash["no_log"]?)
      task.no_log_explicit = !task_hash["no_log"]?.nil?
      # An unconvertible no_log: still masks: real's update_result_no_log
      # falls back to True with its "Invalid no_log value for task, output
      # will be masked" warning while the result is recorded (issue #2922).
      if (no_log_invalid = invalid_bool_keyword_repr(task_hash["no_log"]?))
        task.no_log_invalid = no_log_invalid
        task.no_log = true
      end
      task.no_log_own_scope = written_no_log_scope(task_hash, source_file, source_map, source_prefix, source_index)
      if play
        task.no_log_parent_scope = play.no_log_scope
        if !task.no_log_explicit? && (scope = play.no_log_scope)
          scope.apply(task)
        end
      end
      # `ignore_unreachable:` - the task's OWN keyword first, else the
      # ambient play/block scope (Ansible's precedence is task > block >
      # play; play.ignore_unreachable is temporarily the enclosing
      # block's value while its children parse). Reading only the task's
      # own key made a play-level `ignore_unreachable: true` a no-op:
      # the host still halted the run as unreachable (issue #1480).
      if own_ignore_unreachable = task_hash["ignore_unreachable"]?
        task.ignore_unreachable = parse_become_value(own_ignore_unreachable) || false
      elsif play
        task.ignore_unreachable = play.ignore_unreachable?
      end
      # `throttle:` - the task's OWN keyword first, else the ambient
      # play/block scope, exactly like `timeout:` below (Ansible's
      # precedence is task > block > play; play.throttle_value is
      # temporarily the enclosing block's value while its children parse).
      own_throttle = sourced_throttle_value(task_hash["throttle"]?, source_file, source_map, source_prefix, source_index)
      task.throttle_value =
        if own_throttle.written? || play.nil?
          own_throttle
        else
          play.throttle_value
        end
      # Ansible's precedence is task > block > play; play.remote_user is
      # temporarily the enclosing block's value while its children parse
      # (see parse_block_task).
      task.remote_user = task_hash["remote_user"]?.try { |entry| safe_yaml_to_string(entry).strip } ||
                         play.try(&.remote_user)
      # `port:` - the task's OWN keyword first, else the ambient play/block
      # value parse_block_task left on Play (nearest wins). A Block's own
      # wrapper task is skipped: its children inherit through that ambient
      # value, so the wrapper must not freeze a copy.
      unless vars_kind == "Block"
        own_port = PortKeyword.parse(task_hash["port"]?)
        if own_port.written?
          if play
            task.inherited_port = play.port
            task.inherited_port_expr = play.port_expr
            task.inherited_port_invalid = play.port_invalid
            task.inherited_port_origin = play.port_origin
          end
          task.port = own_port.number
          task.port_expr = own_port.expr
          task.port_invalid = own_port.invalid
          task.port_origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "port")
        elsif play
          task.port = play.port
          task.port_expr = play.port_expr
          task.port_invalid = play.port_invalid
          task.port_origin = play.port_origin
        end
      end
      task.debugger = task_hash["debugger"]?.try { |entry| safe_yaml_to_string(entry).strip }
      task.debugger_invalid = invalid_debugger_value(task_hash["debugger"]?)
      if play
        task.inherited_invalid = layer_invalid_keywords(play.invalid_keywords, task_hash) { nil }
        task.no_log = true if task.inherited_invalid["no_log"]?.try(&.value)
      else
        task.inherited_invalid = layer_invalid_keywords(task.inherited_invalid, task_hash) { nil }
      end
      # `timeout:` - the task's OWN keyword first; unset falls back to the
      # ambient play/block scope (play.task_timeout is temporarily the
      # enclosing block's value while its children parse - see
      # parse_block_task). Ansible's own precedence is task > block >
      # play; live-verified vs 2.19.11 at all three levels plus a
      # roles: entry.
      own_timeout, own_timeout_expr = parse_timeout_value(task_hash["timeout"]?)
      own_timeout_invalid = invalid_int_keyword_repr(task_hash["timeout"]?)
      own_timeout_origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "timeout")
      if own_timeout.nil? && own_timeout_expr.nil? && own_timeout_invalid.nil? && play
        task.timeout = play.task_timeout
        task.timeout_expr = play.task_timeout_expr
        task.timeout_invalid = play.task_timeout_invalid
        task.timeout_origin = play.task_timeout_origin
      else
        if play && (own_timeout_expr || own_timeout_invalid)
          task.inherited_timeout = play.task_timeout
          task.inherited_timeout_expr = play.task_timeout_expr
          task.inherited_timeout_invalid = play.task_timeout_invalid
          task.inherited_timeout_origin = play.task_timeout_origin
        end
        task.timeout = own_timeout
        task.timeout_expr = own_timeout_expr
        task.timeout_invalid = own_timeout_invalid
        task.timeout_origin = own_timeout_origin
      end
      task.module_defaults = parse_module_defaults(task_hash["module_defaults"]?)

      if tags_yaml = task_hash["tags"]?
        task.tags = flatten_tag_list(tags_yaml)
        # Real warns for a Block's tags BEFORE its children load, so
        # parse_block_task emits that one itself (see there).
        unless vars_kind == "Block"
          warn_reserved_tagnames(tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/tags")
        end
      end

      # A non-mapping `vars:` (a sequence of single-key mappings is the
      # shape real roles ship) is ansible-core's own playbook-load refusal
      # - Base._load_vars, rc=4, before any play banner - never a silently
      # dropped keyword (issue #815, lullis.certbot_nginx's "install
      # vhosts" task). An explicit null `vars:` stays legal.
      if (vars_raw = task_hash["vars"]?) && !vars_raw.raw.nil? && vars_raw.as_h?.nil?
        raise_non_dict_vars(vars_kind, source_file, source_map, task_source_prefix(source_prefix, source_index))
      end
      if vars_yaml = task_hash["vars"]?.try(&.as_h?)
        vars = Hash(String, JSON::Any).new
        vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true)) }
        task.vars = vars
      end

      # Parse notify (can be string or array)
      if notify_yaml = task_hash["notify"]?
        if notify_yaml.as_s?
          task.notify = [notify_yaml.as_s]
        elsif notify_yaml.as_a?
          task.notify = notify_yaml.as_a.map(&.as_s)
        end
      end

      # Parse listen (string or array of topics) - same shape rule as
      # notify: directly above. Lives here rather than in #parse_task's tail
      # because the include family parsers all funnel through this method
      # AFTER their own early-return dispatch (live-verified vs 2.19.11:
      # an UNNAMED include_tasks: handler reached via its listen: topic runs).
      apply_listen(task, task_hash)

      # The include family's parsers (include_tasks:/include_role:/
      # include_vars:/validate_argument_spec:) return before #parse_task's
      # own task-keyword tail, so these parse here (live-verified vs 2.21.6,
      # issue #1467). A Block keeps its own ambient-scope handling in
      # #parse_block_task - its children take the play/block value from
      # there, so the block Task itself must not shadow it.
      unless vars_kind == "Block"
        if (own_check_mode = parse_optional_bool_or_template(task_hash["check_mode"]?)).nil? &&
           (own_check_mode_expr = template_expression(task_hash["check_mode"]?)).nil?
          task.check_mode = play.try(&.check_mode?)
          task.check_mode_expr = play.try(&.check_mode_expr)
        else
          task.inherited_check_mode = play.try(&.check_mode?)
          task.inherited_check_mode_expr = play.try(&.check_mode_expr)
          task.check_mode = own_check_mode
          task.check_mode_expr = own_check_mode_expr
        end
        if (own_diff_mode = parse_optional_bool_or_template(task_hash["diff"]?)).nil? &&
           (own_diff_mode_expr = template_expression(task_hash["diff"]?)).nil?
          task.diff_mode = play.try(&.diff_mode?)
          task.diff_mode_expr = play.try(&.diff_mode_expr)
        else
          task.inherited_diff_mode = play.try(&.diff_mode?)
          task.inherited_diff_mode_expr = play.try(&.diff_mode_expr)
          task.diff_mode = own_diff_mode
          task.diff_mode_expr = own_diff_mode_expr
        end
        task.check_mode_invalid = invalid_bool_keyword_text(task_hash["check_mode"]?)
        task.diff_mode_invalid = invalid_bool_keyword_text(task_hash["diff"]?)
        task.run_once = parse_become_value(task_hash["run_once"]?) || false
        task.run_once_explicit = !task_hash["run_once"]?.nil?
        task.run_once_invalid = invalid_bool_keyword_text(task_hash["run_once"]?)
        task.run_once_expr = template_expression(task_hash["run_once"]?) ||
                             (task_hash["run_once"]?.nil? ? play.try(&.run_once_expr) : nil)
        task.any_errors_fatal = parse_become_value(task_hash["any_errors_fatal"]?) || false
        task.any_errors_fatal_explicit = !task_hash["any_errors_fatal"]?.nil?
        task.any_errors_fatal_invalid = invalid_bool_keyword_text(task_hash["any_errors_fatal"]?)
        task.any_errors_fatal_expr = template_expression(task_hash["any_errors_fatal"]?) ||
                                     (task_hash["any_errors_fatal"]?.nil? ? play.try(&.any_errors_fatal_expr) : nil)
      end
    end

    # Real include_vars action's own argument classification
    # Observed behavior: VALID_DIR_ARGUMENTS,
    # VALID_FILE_ARGUMENTS, VALID_ALL. Anything else fails the task at
    # RUN time ("<key> is not a valid option in include_vars") - see
    # parse_include_vars_task / execute_include_vars.
    INCLUDE_VARS_DIR_ARGS  = ["dir", "depth", "files_matching", "ignore_files", "extensions", "ignore_unknown_extensions"]
    INCLUDE_VARS_FILE_ARGS = ["file", "_raw_params"]
    INCLUDE_VARS_ALL_ARGS  = ["name", "hash_behaviour"]

    # The inline `validate_argument_spec:` task (see the dispatch comment
    # above): the action's own args are `argument_spec` (required - a
    # literal dict here, or a Jinja string kept raw for execution-time
    # templating) and `provided_arguments` (optional). Everything else
    # (when:/ignore_errors:/tags:/vars:/register:/notify:) goes through
    # the shared parse_common_task_attributes like every other
    # controller-side pseudo-module.
    private def self.parse_validate_argument_spec_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), value : YAML::Any, play : Play? = nil, handler : Bool = false, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0) : Task
      task = Task.new(name, Task::VALIDATE_ARGUMENT_SPEC_MODULE)
      task.validate_argument_spec_inline = true

      # mod_args refuses a non-string, non-mapping action value before any
      # task exists: "unexpected parameter type in action: <class '...'>",
      # the whole-playbook abort (rc=4, no play banner) the generic task
      # parser raises too (`validate_argument_spec: [a]`).
      if !value.as_h? && !value.as_s? && !value.raw.nil?
        type_name = unexpected_meta_param_type(value) ||
                    "#{DATATAG_PREFIX}_AnsibleTaggedDict"
        raise MetaActionTypeError.new(origin_error_render(
          unexpected_parameter_message(type_name),
          source_file, source_map, task_source_prefix(source_prefix, source_index)))
      end

      if hash = value.as_h?
        spec = hash["argument_spec"]?
        if spec_hash = spec.try(&.as_h?)
          options = Hash(String, JSON::Any).new
          spec_hash.each { |key, spec_value| options[key.to_s] = Vault.yaml_value_to_json(spec_value) }
          task.validate_argument_spec_options = options
        elsif spec_raw = spec.try(&.as_s?)
          task.validate_argument_spec_raw_options = spec_raw
        elsif spec
          # Neither mapping nor string: real's action plugin fails the task
          # with the value's own Python class before any validation runs
          # (issue #764), and that name follows the YAML VALUE's type -
          # capture it here, where the executor can no longer tell an
          # explicit null from an absent key.
          task.validate_argument_spec_non_dict_type = include_arg_type_name(spec)
        end
        if provided_value = hash["provided_arguments"]?
          if provided_hash = provided_value.as_h?
            provided = Hash(String, JSON::Any).new
            provided_hash.each { |key, item_value| provided[key.to_s] = Vault.yaml_value_to_json(item_value) }
            task.validate_argument_spec_provided = provided
          elsif provided_raw = provided_value.as_s?
            task.validate_argument_spec_raw_provided = provided_raw
          else
            # Real's action plugin checks provided_arguments' type the same
            # way as argument_spec's (a bare int/list/null fails with its own
            # Python class before any option validation), so capture the
            # class here where an explicit null is still distinguishable
            # from an absent key.
            task.validate_argument_spec_non_dict_provided_type = include_arg_type_name(provided_value)
          end
        end
      end

      # The action plugin's required-arg check reads the FINALIZED args
      # dict. Capture the non-keyword keys (YAML order) only when
      # `argument_spec:` is absent, the one shape that reaches that check;
      # a bare `validate_argument_spec:` (null) arrives with {}.
      if hash = value.as_h?
        unless hash.has_key?("argument_spec")
          args = Hash(String, JSON::Any).new
          hash.each do |key, item|
            key_str = key.to_s
            next if SPECIAL_KEYS.includes?(key_str)
            next if key_str == "validate_argument_spec" ||
                    key_str == "ansible.builtin.validate_argument_spec" ||
                    key_str == "ansible.legacy.validate_argument_spec"
            args[key_str] = Vault.yaml_value_to_json(item)
          end
          task.validate_argument_spec_missing_args = args
        end
      elsif value.raw.nil?
        task.validate_argument_spec_missing_args = Hash(String, JSON::Any).new
      end

      parse_common_task_attributes(task, task_hash, play, handler ? "Handler" : "Task", source_file, source_map, source_prefix, source_index)
      # become: lives outside parse_common_task_attributes; every other
      # dedicated parser applies it explicitly, and this one used not to -
      # an unconvertible become: left become_invalid nil, so the executor's
      # keyword probe never fired and the task reported ok where real fails
      # it at keyword post-validation (issue #1505).
      apply_become_keywords(task, task_hash, play) if play
      # delegate_to: is parsed only by the generic #parse_task tail, so this
      # dedicated parser left an inline validate_argument_spec task with a
      # nil delegate_to and its result lines printed `ok: [host]` where real
      # stamps `host -> delegate` (CallbackBase.host_label reads the task
      # keyword even though the action itself always runs controller-side) -
      # the kpg generator's delegated validation task, issue #1530. Same gap
      # include_vars: had (issue #89).
      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
      # register: is NOT part of parse_common_task_attributes - every
      # parser sets it in its own tail. This one used to drop it, so a
      # user-written validate_argument_spec task's register: stayed
      # undefined for a later `when: <reg> is not skipped` (issue #1080,
      # live-verified vs 2.19.11).
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)
      task
    end

    # include_vars: - a controller-side pseudo-module ("_include_vars").
    # It reads a YAML file from the *controller* and merges it into the
    # variable context, so there is no plugin binary and nothing runs on
    # the target. Accepts the bare-string form (`include_vars: x.yml`) and
    # the dict form with `file:`/`name:`.
    private def self.parse_include_vars_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), value : YAML::Any, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, play : Play? = nil, handler : Bool = false) : Task
      task = Task.new(name, Task::INCLUDE_VARS_MODULE)

      if hash = value.as_h?
        # include_vars validates its args at RUN time (unknown key first, then
        # file/dir mixing), as failed tasks - not parse-time hard-stops as before.
        invalid_arg = nil
        dirs = 0
        files = 0
        # Ansible 2.19's chain templar rebuilds the task-args mapping with a
        # SORTED keys() iteration (_internal/_templating/_chain_templar.py's
        # LayeredTemplarMapping.keys), so the action's first-invalid-key
        # report comes out in alphabetical key order, not YAML order - e.g.
        # `files_macthing:` after `free-form:` still reports files_macthing
        # because "files_macthing" < "free-form".
        hash.keys.map(&.to_s).sort!.each do |k|
          if INCLUDE_VARS_DIR_ARGS.includes?(k)
            dirs += 1
          elsif INCLUDE_VARS_FILE_ARGS.includes?(k)
            files += 1
          elsif INCLUDE_VARS_ALL_ARGS.includes?(k)
            # pass
          else
            invalid_arg = k
            break
          end
        end
        task.include_vars_invalid_arg = invalid_arg
        task.include_vars_mixed = invalid_arg.nil? && dirs > 0 && files > 0

        dir = hash["dir"]?
        if dir
          # A dir: value is not automatically a path in real: a FALSY one
          # (0, 0.0, false, "", [], {}, a bare `dir:`) is discarded by
          # `if not self.source_dir and not self.source_file` and leaves
          # the plain null-file failure, and a TRUTHY non-string one
          # crashes os.path.join with its Python type name (see
          # include_vars_path_kind). The dir:-only sibling options are
          # only read when a real dir: is in play, exactly like Ansible's
          # _set_dir_defaults.
          dir_str, task.include_vars_dir_type_error = include_vars_path_kind(dir)
          if dir_str
            task.include_vars_dir = dir_str
            task.include_vars_origin_key = "dir"
            task.include_vars_depth = hash["depth"]?.try { |depth_val| safe_yaml_to_string(depth_val) }
            task.include_vars_files_matching = hash["files_matching"]?.try { |pattern| safe_yaml_to_string(pattern) }
            task.include_vars_ignore_files = hash["ignore_files"]?.try do |list|
              if (entries = list.as_a?)
                entries.map { |entry| safe_yaml_to_string(entry) }
              else
                task.include_vars_ignore_files_string_deprecated = true
                [safe_yaml_to_string(list)]
              end
            end
            task.include_vars_ignore_unknown_extensions = parse_become_value(hash["ignore_unknown_extensions"]?) || false
            task.include_vars_extensions = hash["extensions"]?.try do |list|
              if (entries = list.as_a?)
                entries.map { |entry| safe_yaml_to_string(entry) }
              else
                task.include_vars_extensions_type_error = true
                [safe_yaml_to_string(list)]
              end
            end
          end
        elsif file = hash["file"]?
          # Same three-way split for file: (see above), with the crash
          # landing in the dataloader's source.split('/') instead of
          # os.path.join. A bare YAML `file:` with no value lands here
          # too, and is simply discarded.
          file_str, task.include_vars_file_type_error = include_vars_path_kind(file)
          task.include_vars_file = file_str
          task.include_vars_origin_key = "file"
        end
        task.include_vars_name = hash["name"]?.try do |name_val|
          # The `name:` value becomes the FACTS KEY verbatim (real
          # include_vars.py's `scope[self.return_results_as_name] =
          # results`), so a non-string YAML literal keeps its native type
          # across the string property the same way task params do
          # (NON_STRING_PARAM_PREFIX) - the executor stringifies truthy
          # scalars for the JSON dump and crashes on the unhashable
          # containers exactly like Ansible's dict-key assignment, and a
          # falsy value (0/false/""/null/[]/{}) skips the wrap entirely.
          name_val.as_s? || (Krikri::NON_STRING_PARAM_PREFIX + name_val.to_json)
        end
        task.include_vars_hash_behaviour = hash["hash_behaviour"]?.try { |behaviour| safe_yaml_to_string(behaviour) }
      else
        # The free-form form (`include_vars: foo.yml`) is Ansible's
        # _raw_params. A non-string, non-mapping value never becomes one:
        # mod_args refuses it before the action plugin is ever reached -
        # "unexpected parameter type in action: <class '...'>", the same
        # whole-playbook abort (rc=4, no play banner) import_tasks:/
        # include_tasks:/include_role: already raise.
        if !value.as_s? && !value.raw.nil?
          type_name = unexpected_meta_param_type(value) ||
                      "#{DATATAG_PREFIX}_AnsibleTaggedDict"
          raise_include_directive_error(
            unexpected_parameter_message(type_name),
            true, source_file, source_map, source_prefix, source_index)
        end
        task.include_vars_file = value.as_s?
        task.include_vars_origin_key = "include_vars"
      end

      parse_common_task_attributes(task, task_hash, play, handler ? "Handler" : "Task", source_file, source_map, source_prefix, source_index)
      # Same missing become: as the validate_argument_spec parser above: an
      # unconvertible become: (the play's or the task's own) must reach the
      # task so execute_include_vars's keyword probe fails it like real
      # does (issue #1505).
      apply_become_keywords(task, task_hash, play) if play

      # changed_when:/failed_when: live outside parse_common_task_
      # attributes (only the generic #parse_task path sets them), so this
      # dedicated include_vars: parser reads them itself - real applies
      # failed_when: to include_vars:'s own file-not-found failure like
      # any other task result (rounds 900991/900994).
      task.changed_when = task_hash["changed_when"]?.try { |v| optional_condition_to_string(v) }
      task.failed_when = task_hash["failed_when"]?.try { |v| optional_condition_to_string(v) }

      # delegate_to: never reached this dedicated parser either - the
      # generic #parse_task path parses it, so include_vars: inherits the
      # delegated host label real stamps (issue #89).
      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }

      # `register:` is not covered by parse_common_task_attributes, so
      # this dedicated include_vars: parser reads it itself.
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)

      if tags_yaml = task_hash["tags"]?
        task.tags = flatten_tag_list(tags_yaml)
      end

      # with_first_found: is the loop form this module is almost always
      # paired with - "load whichever of these files exists".
      if with_first_found = task_hash["with_first_found"]?
        task.loop_first_found = parse_first_found(with_first_found)
        task.loop_first_found_skip = first_found_skip?(with_first_found)
        task.loop_first_found_string_form = first_found_string_form?(with_first_found)
        task.loop_first_found_paths = parse_first_found_paths(with_first_found)
      elsif with_fileglob = task_hash["with_fileglob"]?
        # `with_fileglob:` (geerlingguy.php_versions' own "Include OS-
        # specific variables." - `include_vars: "{{ item }}" with_
        # fileglob: ["{{ role_path }}/vars/{{ ansible_facts.os_family
        # }}.yml", ...]`) was never recognized here at all - unlike the
        # generic task parser (which sets task.loop_fileglob for every
        # OTHER module), this dedicated include_vars: parser only ever
        # checked with_first_found:/loop:. `item` stayed completely
        # unbound, so `include_vars: "{{ item }}"` rendered to the
        # literal text "undefined" - failing with "include_vars: file
        # not found: undefined" instead of globbing the vars/ directory
        # the way Ansible does. Found benchmarking round168's
        # geerlingguy.php_versions on Ubuntu 22.04.
        task.loop_fileglob = with_fileglob.as_a?.try(&.map(&.as_s)) || [with_fileglob.as_s]
      elsif loop_yaml = task_hash["loop"]?.try(&.as_a?)
        task.loop_items = loop_yaml.map { |item| JSON.parse(item.to_json) }
        # The keyword a literal item list was written under is what
        # attributes a top-level fact read inside an item: the item render
        # is part of loop-SOURCE resolution, and real pins the block at the
        # element that named the fact (issue #2075, PowerDNS.pdns' looped
        # include_vars: printed none where real prints one).
        task.loop_literal_kind = "loop"
      elsif template_loop = find_loop_template(task_hash)
        # A TEMPLATED loop: (`loop: "{{ query(...) }}"`) isn't a literal
        # YAML list, so resolve it via find_loop_template like every other
        # task-parsing path (round 165).
        task.loop_template_kind = template_loop[0]
        task.loop_template = template_loop[1]
        task.loop_template_array_wrapped = template_loop[2]
      elsif with_items = task_hash["with_items"]?.try(&.as_a?)
        # A literal with_items: array must parse here too (include once per item,
        # issue #264), placed after find_loop_template so the one-element
        # whole-template array form is still recognized as a template source.
        task.loop = with_items.map { |item| JSON.parse(item.to_json) }
        task.loop_items = task.loop
        task.loop_items_needs_flatten = true
        task.loop_literal_kind = "with_items"
      elsif with_list = task_hash["with_list"]?
        # with_list: IS loop: under its legacy name - see parse_with_list_items.
        task.loop_items = parse_with_list_items(with_list)
      elsif with_items_scalar = scalar_with_items_value(task_hash)
        # A BARE scalar with_items:/with_list: source (no {{ }}) is ONE
        # literal item - real wraps non-lists (`with_items: strongswan` ->
        # item=strongswan; probed vs 2.19.11, round 5410000).
        task.loop = [with_items_scalar]
        task.loop_items = task.loop
      elsif generic_lookup = find_generic_lookup_loop(task_hash)
        task.loop_lookup_plugin = generic_lookup[0]
        task.loop_lookup_terms = generic_lookup[1]
        task.loop_lookup_scalar = generic_lookup[2]
      end

      # loop_control.loop_var - exposes the loop item under a custom
      # name (Ansible default "item"); parsed here like every other
      # task-parsing branch (round165).
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, source_index)

      task
    end

    # meta: pseudo-module ("_meta") acting on executor state, not a plugin.
    # Supported actions: the SUPPORTED_META_ACTIONS set (see TaskExecutor#execute_meta
    # for semantics). end_batch ~ end_play (no serial batching); role_complete is
    # accepted/inert though undocumented (issue #2633).
    SUPPORTED_META_ACTIONS = Set{"clear_facts", "flush_handlers", "end_host", "end_play", "clear_host_errors", "noop", "refresh_inventory", "end_batch", "end_role", "reset_connection", "role_complete"}

    private def self.parse_meta_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), meta_yaml : YAML::Any, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", index : Int32 = 0, handler : Bool = false) : Task
      task = Task.new(name, Task::META_MODULE)

      # Ansible reads the meta action at STRATEGY time, so null/mapping/unrecognized
      # is a mid-run abort after the banners (rc=1, no recap; live-verified vs
      # 2.19.11): null/mapping/empty report as None, unknown strings verbatim.
      # Only non-string scalar/container values are refused at load.
      if class_name = unexpected_meta_param_type(meta_yaml)
        raise MetaActionTypeError.new(origin_error_render(
          unexpected_parameter_message(class_name),
          source_file, source_map, task_source_prefix(source_prefix, index)))
      end

      # This branch never goes through parse_common_task_attributes, so the
      # `with_<name>:` attribute validation has to run here too - real builds
      # a meta: task as an ordinary Task, and a with_ name that is no lookup
      # is refused at load time like any other task's (issue #2800).
      validate_loop_keywords(task_hash, handler ? "Handler" : "Task", source_file, source_map, source_prefix, index)
      validate_listen_attribute(task_hash, handler ? "Handler" : "Task", source_file, source_map, source_prefix, index)
      # A handler's meta: task still needs its listen: topics stored or a
      # notify by topic cannot find it (parse_common_task_attributes does
      # this for other handlers; this branch bypasses it).
      apply_listen(task, task_hash)

      if action = meta_yaml.as_s?
        task.meta_action = meta_raw_params(action)
      end

      # `tags:` on a meta: task. This branch never goes through
      # parse_common_task_attributes, so read tags here: real selects tags
      # on the play iterator before the strategy's meta dispatch, so a
      # tag-excluded meta prints no banner and takes no effect (issue #2633).
      if tags_yaml = task_hash["tags"]?
        task.tags = flatten_tag_list(tags_yaml)
      end

      # `when:` on a meta: task: this early-return branch skips #parse_task's
      # generic keyword tail, so parse when: here - real honors it, e.g. for
      # conditional `meta: end_host` (verified against ansible-playbook).
      task.when_condition = task_hash["when"]?.try { |v| optional_condition_to_string(v) }
      task.when_condition_list = task_hash["when"]?.try { |v| condition_to_list(v) }
      task.non_string_when_clauses = task_hash["when"]?.try { |v| non_string_condition_clauses(v) }
      task.non_string_when_clause_set = Set(String).new(task.non_string_when_clauses || [] of String)

      # Task-level `vars:` on meta: must be captured (Ansible evaluates when:
      # against the task's own vars:); raw values render lazily at evaluation.
      # A non-mapping vars: is the Base._load_vars load refusal (issue #815).
      if (meta_vars_raw = task_hash["vars"]?) && !meta_vars_raw.raw.nil? && meta_vars_raw.as_h?.nil?
        raise_non_dict_vars(handler ? "Handler" : "Task", source_file, source_map, task_source_prefix(source_prefix, index))
      end
      if vars_yaml = task_hash["vars"]?.try(&.as_h?)
        vars = Hash(String, JSON::Any).new
        vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true)) }
        task.vars = vars
      end

      task
    end

    # The meta: action real's strategy reads back (`_raw_params`), from
    # a free-form value. `meta` is not one of ansible's FREEFORM_ACTIONS,
    # so mod_args parses the value with parse_kv(check_raw=False): every
    # token carrying an unescaped '=' becomes an argument and only the
    # '='-free tokens are joined back into _raw_params (splitter.join_args,
    # a plain space join). A `meta: clear_facts foo=bar` is therefore
    # clear_facts with a stray argument real silently ignores,
    # `meta: foo=bar` leaves no raw text at all (None), and only a
    # genuinely unrecognized remainder reaches the invalid-meta abort
    # (issue #2633, live-verified against ansible-core 2.21.6 - including
    # that an unrendered `{{ var }}` remainder prints back verbatim, since
    # meta does not template its action).
    private def self.meta_raw_params(value : String) : String?
      raw = Array(String).new
      split_shell_like(strip_line_continuation_tokens(value)).each do |token, _|
        decoded = decode_kv_escapes(token)
        next if find_unescaped_kv_separator(decoded)
        raw << decoded
      end
      raw.empty? ? nil : raw.join(" ")
    end

    # The Python class name Ansible's mod_args refuses for a non-string,
    # non-mapping free-form meta value (nil for acceptable shapes).
    # Bools ride untagged ("<class 'bool'>"); the other scalars/containers
    # carry 2.19's datatag subclasses.
    # Ansible's datatag package prefix - every _AnsibleTagged* class name
    # below is spelled with it (issue #3285 dedup of 5 drifting tables).
    DATATAG_PREFIX = "ansible.module_utils._internal._datatag."

    # Base._validate_attributes' suppression hint, spelled identically
    # at every invalid-attribute refusal (issue #3285).
    INVALID_ATTRIBUTE_SUPPRESSION = "This error can be suppressed as a warning using the \"invalid_task_attribute_failed\" configuration"

    private def self.invalid_attribute_message(key : String, kind : String) : String
      "'#{key}' is not a valid attribute for a #{kind}\n#{INVALID_ATTRIBUTE_SUPPRESSION}"
    end

    # The one datatag class-name table (issue #3285): Ansible's Python
    # type() spelling for a YAML value - tagged subclasses for str/int/
    # float/list/dict/date, plain "bool"/"NoneType" for the untagged
    # scalars.
    private def self.datatag_type_name(raw : Nil | Bool | Int64 | Float64 | String | Time | Array(YAML::Any) | Hash(YAML::Any, YAML::Any) | Set(YAML::Any) | Slice(UInt8)) : String
      case raw
      when String           then "#{DATATAG_PREFIX}_AnsibleTaggedStr"
      when Int64            then "#{DATATAG_PREFIX}_AnsibleTaggedInt"
      when Float64          then "#{DATATAG_PREFIX}_AnsibleTaggedFloat"
      when Bool             then "bool"
      when Array(YAML::Any) then "#{DATATAG_PREFIX}_AnsibleTaggedList"
      when Time             then "#{DATATAG_PREFIX}_AnsibleTaggedDate"
      when nil              then "NoneType"
      else                       "#{DATATAG_PREFIX}_AnsibleTaggedDict"
      end
    end

    private def self.unexpected_parameter_message(type_name : String) : String
      "unexpected parameter type in action: <class '#{type_name}'>"
    end

    private def self.unexpected_meta_param_type(meta_yaml : YAML::Any) : String?
      case meta_yaml.raw
      when Int64, Float64, Bool, Array(YAML::Any)
        datatag_type_name(meta_yaml.raw)
      end
    end

    # Python class name of a YAML value as Ansible 2.19's datatag types
    # render it in "Expected a string/dict for X but got <class ...>
    # instead" messages (live-verified vs 2.19.11: strings, ints, floats
    # and lists ride the tagged subclasses, bools are plain, and an
    # explicit YAML null is NoneType).
    private def self.include_arg_type_name(yaml : YAML::Any) : String
      datatag_type_name(yaml.raw)
    end

    # The include directive's name exactly as written in the task
    # ("include_role", "ansible.builtin.import_tasks", ...) -
    # Ansible's validation messages use task.action, which is the
    # as-written spelling, not a canonical FQCN (live-verified vs
    # 2.19.11: a short-form `include_role: {}` errors as "... for
    # include_role.").
    private def self.written_directive_key(task_hash : Hash(YAML::Any, YAML::Any), name : String) : String
      task_hash.keys.each do |key|
        key_str = key.to_s
        return key_str if key_str == name || key_str == "ansible.builtin.#{name}" || key_str == "ansible.legacy.#{name}"
      end
      name
    end

    # Python truthiness of an include directive argument value - Ansible's
    # check_options branches on `if not task.args.get(...)` and
    # `if apply_attrs and ...`, so an empty string, null, false, 0 and an
    # empty mapping are all falsy there.
    private def self.include_arg_truthy?(yaml : YAML::Any?) : Bool
      return false unless yaml
      case raw = yaml.raw
      when nil                        then false
      when Bool                       then raw
      when Int64                      then raw != 0
      when Float64                    then raw != 0.0
      when String                     then !raw.empty?
      when Hash(YAML::Any, YAML::Any) then !raw.empty?
      when Array(YAML::Any)           then !raw.empty?
      else                                 true
      end
    end

    # include_vars file:/dir: kind as {path, type_error}: non-empty string = path;
    # falsy = {nil,nil}; truthy non-string crashes with its Python type name
    # (live-verified vs 2.21.6: tagged int/float/list/dict, bools plain).
    private def self.include_vars_path_kind(yaml : YAML::Any) : {String?, String?}
      case raw = yaml.raw
      when String
        raw.empty? ? {nil, nil} : {raw, nil}
      else
        return {nil, nil} unless include_arg_truthy?(yaml)
        type_name = datatag_type_name(raw).split('.').last
        {nil, type_name}
      end
    end

    # Ansible's Task.preprocess_data loop rewrite runs BEFORE any
    # attribute validation or directive load - a second loop source
    # (a literal `loop:` plus any `with_<lookup>:`) refuses with
    # "duplicate loop in task: <lookup>", and a valueless `with_*`
    # with "you must specify a value when using <key>" - both rc=1
    # with the task's own Origin (live-verified vs 2.21.6). A literal
    # `loop: null` does not count (real's check is `is not None`), and
    # the FIRST offending with_ key in playbook order is the one named
    # (the ds walk is ordered). Blocks never reach this (Block has no
    # such preprocess - its loop keys are plain invalid attributes).

    # True when the raw task hash carries a loop source real's
    # preprocess would produce (non-null `loop:` or any known
    # `with_<lookup>:` key, valueless or not - the dup/null refusals
    # already fired by the time this runs).
    private def self.task_hash_has_loop?(task_hash : Hash(YAML::Any, YAML::Any)) : Bool
      (v = task_hash["loop"]?) && !v.raw.nil? ? true : task_hash.any? { |key, _| loop_keyword_name?(key) }
    end

    # Real's preprocess rewrites a `with_<name>:` key only when <name> is
    # a lookup its loader can resolve (Task.preprocess_data's
    # `k.removeprefix("with_") in lookup_loader`); every other
    # with_-prefixed key is not a loop keyword at all.
    private def self.loop_keyword_name?(key : YAML::Any) : Bool
      name = key.as_s?
      !name.nil? && name.starts_with?("with_") && registered_loop_lookup?(name)
    end

    private def self.raise_loop_preprocess_error(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Nil
      loop_present = (v = task_hash["loop"]?) && !v.raw.nil?
      task_hash.each do |key, value|
        key_str = key.to_s
        next unless loop_keyword_name?(key)
        if loop_present
          render = origin_error_render_at("duplicate loop in task: #{key_str.sub(/^with_/, "")}", source_file, source_map, source_map.try(&.at?(task_prefix)))
          raise LoopPreprocessError.new(render)
        end
        if value.raw.nil?
          render = origin_error_render_at("you must specify a value when using #{key_str}", source_file, source_map, source_map.try(&.at?(task_prefix)))
          raise LoopPreprocessError.new(render)
        end
        loop_present = true
      end
    end

    # Real's helpers.py refusal for a looped STATIC import.
    private def self.raise_static_import_loop_error(action_word : String, source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Nil
      render = origin_error_render_at("You cannot use loops on '#{action_word}' statements. You should use 'include_#{action_word.sub(/^import_/, "")}' instead.", source_file, source_map, source_map.try(&.at?(task_prefix)))
      raise IncludeDirectiveError.new(render)
    end

    private def self.raise_include_directive_error(message : String, with_origin : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      render = if with_origin
                 origin_error_render(message, source_file, source_map, task_source_prefix(source_prefix, source_index))
               else
                 # The FROM_ARGS raise carries no obj=data, so real renders
                 # just the [ERROR] line - no Origin block, no trailing
                 # blank (live-verified vs 2.19.11).
                 "[ERROR]: #{message}\n"
               end
      raise IncludeDirectiveError.new(render)
    end

    # The stderr block Ansible prints when an import_role:'s boolean keyword
    # cannot be converted to a bool at playbook-load time: the same
    # rendering as any other error block (collapsed brief, then the two
    # non-collapsible cause links - "Error processing keyword 'x'." and
    # the conversion error - each with the VALUE's own Origin block),
    # minus the task-level "Task failed." link Ansible's dynamic include_role:
    # form has, because no task ever ran. Built here because the source
    # map lives here.
    private def self.role_bool_keyword_render(failure : RoleBoolKeywords::Failure, source_file : String?) : String
      origin = if pos = failure.origin
                 source_file.try { |path| ErrorBlock.origin_context(path, pos[0], pos[1]) }
               end
      keyword = ErrorBlock.keyword_chain(failure.keyword, failure.conversion_message, origin, origin)
      "[ERROR]: " + ErrorBlock.format_event(keyword)
    end

    # Stderr block for an undefined var in a static import path (live-verified vs
    # 2.19.11): two-segment cause chain, inner Origin at the path VALUE (file: in
    # mapping form). Nil without a source position (renders bare).
    private def self.static_import_undefined_render(import_path : String, cause : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32, directive_key : String = "import_tasks", value_key : String? = nil) : String?
      return nil unless source_file && source_map
      prefix = task_source_prefix(source_prefix, source_index)
      task_pos = source_map.at?(prefix)
      value_pos = source_map.at?(value_key ? "#{prefix}/#{directive_key}/#{value_key}" : "#{prefix}/#{directive_key}")
      # A mapping form without the expected argument node in the map (a
      # non-scalar file value) falls back to the directive's own position
      # rather than dropping the block.
      value_pos ||= source_map.at?("#{prefix}/#{directive_key}")
      return nil unless task_pos && value_pos
      path = File.expand_path(source_file)
      cause_node = ErrorBlock::Node.new(cause, source_context: ErrorBlock.origin_context(path, value_pos[0], value_pos[1]))
      node = ErrorBlock::Node.new(
        "Error when evaluating variable in import path '#{import_path}'.",
        source_context: ErrorBlock.origin_context(path, task_pos[0], task_pos[1]),
        help_text: "When using static imports, ensure that any variables used in their names are defined in vars/vars_files\n" \
                   "or extra-vars passed in from the command line. Static imports cannot use variables from facts or inventory\n" \
                   "sources like group or host vars.")
      node.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause_node)
      "[ERROR]: " + ErrorBlock.format_event(node)
    end

    # The `with_<lookup>:` key an import statement carries, if any. See
    # try_parse_import_tasks's attribute/loop checks.
    private def self.import_with_keyword(hash : Hash(YAML::Any, YAML::Any)) : {String, YAML::Any}?
      hash.each do |key, value|
        next unless name = key.as_s?
        return {name, value} if name.starts_with?("with_")
      end
      nil
    end

    # The first `with_<name>:` key naming a lookup real cannot resolve, in
    # playbook key order - the order Base._validate_attributes walks.
    private def self.first_unregistered_loop_keyword(hash : Hash(YAML::Any, YAML::Any)) : String?
      hash.each_key do |key|
        name = key.as_s?
        next unless name && name.starts_with?("with_")
        return name unless registered_loop_lookup?(name)
      end
      nil
    end

    # Whether real treats a `with_<name>:` key as a loop keyword at all:
    # Task.preprocess_data rewrites it only when <name> is in its lookup
    # loader, i.e. ansible.builtin's own lookup plugins plus the builtin
    # runtime's lookup redirect table onto installed collections (bare
    # `flattened`/`filetree`/`dig`/`cartesian`). Any other name (`groups`,
    # `hostvars`, `csv`, `tar`, a typo) is left in the task data and
    # Base._validate_attributes refuses the playbook at load time (issue
    # #2800).
    private def self.registered_loop_lookup?(with_keyword : String) : Bool
      leaf = with_keyword[5..]
      # A collection-qualified lookup (with_community.general.filetree) is
      # a plugin real's loader can find; no local short-name table knows it.
      return true if leaf.includes?('.')
      CollectionIndex.bare_lookup_resolves?(leaf) == true
    end

    # Task._preprocess_with_loop's two load errors, reproduced in
    # declaration order: "duplicate loop in task: <lookup>" when a with_*
    # follows an already-assigned loop, and "you must specify a value when
    # using with_<lookup>" for a null one. nil when neither fires.
    private def self.static_import_loop_preprocess_error(hash : Hash(YAML::Any, YAML::Any)) : String?
      loop_seen = false
      hash.each do |key, value|
        name = key.as_s?
        next unless name
        if name == "loop"
          loop_seen = true unless value.raw.nil?
        elsif name.starts_with?("with_") && registered_loop_lookup?(name)
          lookup = name[5..]
          return "duplicate loop in task: #{lookup}" if loop_seen
          return "you must specify a value when using #{name}" if value.raw.nil?
          loop_seen = true
        end
      end
      nil
    end

    # The loop source a statement carries, or nil for no loop / a null
    # loop:/with_*: (real's Task._loop stays None there).
    private def self.import_loop_value(hash : Hash(YAML::Any, YAML::Any)) : YAML::Any?
      if loop_yaml = hash["loop"]?
        return loop_yaml unless loop_yaml.raw.nil?
      end
      if with_keyword = import_with_keyword(hash)
        return with_keyword[1] unless with_keyword[1].raw.nil?
      end
      nil
    end

    # The stderr block for a static import whose resolved target is
    # missing. ansible-core 2.21 renders the DataLoader's
    # AnsibleFileNotFound as ONE "[ERROR]:" line - the chained OSError
    # folded in with ": " (the head's trailing period dropped), then the
    # exception class's own help text appended after a space (live-
    # verified against 2.21.6). No Origin block: nothing here is a task or
    # a parser error.
    private def self.static_import_missing_file_render(resolved_path : String) : String
      node = ErrorBlock::Node.new(
        "Unable to retrieve file contents. #{NeedleLookup.not_found_message(resolved_path, [] of String)}",
        help_text: "If you are using a module and expect the file to exist on the remote, see the remote_src option.")
      node.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("[Errno 2] No such file or directory: '#{resolved_path}'"))
      "[ERROR]: " + ErrorBlock.format_event(node)
    end

    # ansible-core's own `if not data` test on a loaded tasks document.
    # Python truthiness, not "is the document nil": an empty sequence or
    # mapping, False, 0/0.0 and "" are all falsy, so both a static import
    # (where they warn "file ... is empty and had no tasks to include")
    # and a role's own entry file (RoleLoader) skip them instead of
    # raising the non-list parser refusal.
    def self.tasks_document_falsy?(yaml : YAML::Any) : Bool
      case raw = yaml.raw
      when Nil, Bool
        !raw
      when Int64
        raw == 0
      when Float64
        raw == 0.0
      when String
        raw.empty?
      when Array(YAML::Any)
        raw.empty?
      when Hash(YAML::Any, YAML::Any)
        raw.empty?
      else
        false
      end
    end

    # The stderr block for a tasks document that is a truthy non-list -
    # a static import's target, or a role's own tasks/handlers entry file
    # (whose message names the role, see `role_tasks_not_list_message`).
    # `obj=data` makes real's parser error print the DataLoader's own
    # origin for the document: a str/mapping/date keeps its libyaml
    # line/column and excerpt, an int/float carries only the file tag,
    # and a bool (unrepresentable as a tagged Python scalar) has no
    # origin at all and falls back to the value's repr under "<unknown>"
    # - live-verified vs 2.21.6 for each shape.
    def self.tasks_document_not_list_render(message : String, resolved_path : String, yaml : YAML::Any, source_map : YamlSourceMap?) : String
      case raw = yaml.raw
      when Bool
        "[ERROR]: #{message}\n#{unknown_bool_origin(raw)}\n\n"
      when Int64, Float64
        "[ERROR]: #{message}\nOrigin: #{File.expand_path(resolved_path)}\n\n"
      else
        origin_error_render_at(message, resolved_path, source_map, source_map.try(&.at?("")))
      end
    end

    # Real's message for a role entry file that is a truthy non-list:
    # Role._load_role_data catches the assertion helpers.py's
    # load_list_of_blocks raises and wraps it in a parser error naming
    # the role, so the document's Python `str()` and `type()` spellings
    # follow the base sentence after ": ". The file label stays the
    # role's DEFAULT entry filename even when tasks_from:/handlers_from:
    # selected another file, because real hard-codes it in that message
    # (live-verified vs 2.21.6).
    def self.role_tasks_not_list_message(role_name : String, handler : Bool, yaml : YAML::Any) : String
      entry_file = handler ? "handlers/main.yml" : "tasks/main.yml"
      "The #{entry_file} file for role '#{role_name}' must contain a list of tasks: " \
      "#{tasks_document_str(yaml)} should be a list or None but is <class '#{tasks_document_python_class(yaml)}'>"
    end

    # Python's str() of a YAML scalar/document - a bare string stays
    # unquoted, a container comes out in its repr form (str(dict) IS
    # repr(dict)), and a date prints as its ISO day.
    private def self.tasks_document_str(yaml : YAML::Any) : String
      case raw = yaml.raw
      when String         then raw
      when Bool           then python_bool_text(raw)
      when Int64, Float64 then raw.to_s
      when Time           then raw.to_s("%Y-%m-%d")
      else                     RoleBoolKeywords.python_repr(yaml)
      end
    end

    # Python's type() of the same document, as the DataLoader tags it -
    # bool is Python's own and carries no _AnsibleTagged subclass.
    private def self.tasks_document_python_class(yaml : YAML::Any) : String
      # nil reaches here only via a truthy non-list document, where the
      # historical else arm named it Dict; keep that spelling for nil
      # rather than NoneType.
      return "#{DATATAG_PREFIX}_AnsibleTaggedDict" if yaml.raw.nil?
      datatag_type_name(yaml.raw)
    end

    # A malformed imported task list, as ansible reaches it: the repr and
    # Python class of the `ds` load_list_of_tasks asserts on, and the
    # source-map path of the block whose _load wraps the AssertionError
    # (nil = the top-level implicit group, which has no data tag and so
    # reports "<unknown>").
    record MalformedImportedList,
      repr : String,
      tagged : Bool,
      origin_path : String?,
      section : String = "block"

    private def self.explicit_block_entry?(yaml : YAML::Any) : Bool
      hash = yaml.as_h? || return false
      {"block", "rescue", "always"}.any? { |key| hash.has_key?(YAML::Any.new(key)) }
    end

    # Reproduces load_list_of_blocks' grouping at the imported file's TOP
    # level: consecutive non-block entries become one implicit block (whose
    # list is a fresh plain Python list, hence class 'list' and an
    # "<unknown>" origin), while an explicit block is loaded on its own -
    # its `block:`/`rescue:`/`always:` list goes straight to
    # load_list_of_tasks, so the assertion names that original tagged list
    # and Block._load points the Origin at the block mapping. nil entries
    # are skipped by the grouping but are ordinary non-dicts INSIDE an
    # explicit block's list - matching live 2.21.6 behavior.
    private def self.first_malformed_imported_list(yaml : YAML::Any) : MalformedImportedList?
      list = yaml.as_a? || return nil
      i = 0
      while i < list.size
        item = list[i]
        if item.raw.nil?
          i += 1
          next
        end
        path = i.to_s
        if explicit_block_entry?(item)
          if failure = malformed_explicit_block(item, path)
            return failure
          end
          i += 1
          next
        end
        group = [] of YAML::Any
        while i < list.size && !list[i].raw.nil? && !explicit_block_entry?(list[i])
          group << list[i]
          i += 1
        end
        if group.any? { |entry| entry.as_h?.nil? }
          return MalformedImportedList.new(RoleBoolKeywords.python_repr(YAML::Any.new(group)), false, nil)
        end
      end
      nil
    end

    private def self.malformed_explicit_block(block : YAML::Any, path : String) : MalformedImportedList?
      hash = block.as_h? || return nil
      {"block", "rescue", "always"}.each do |attr|
        list = hash[YAML::Any.new(attr)]?.try(&.as_a?) || next
        list.each_with_index do |child, index|
          if child.as_h?.nil?
            return MalformedImportedList.new(RoleBoolKeywords.python_repr(YAML::Any.new(list)), true, path, attr)
          end
          next unless explicit_block_entry?(child)
          if failure = malformed_explicit_block(child, "#{path}/#{attr}/#{index}")
            return failure
          end
        end
      end
      nil
    end

    # The stderr block for a static import list holding a non-mapping
    # entry. Real's parser error names the whole `ds` list (never the
    # offending element); the implicit-group case also reprints its repr
    # under "<unknown>", while an explicit block's assertion is labeled
    # with that block's own Origin and no extra repr - live-verified vs
    # 2.21.6.
    private def self.malformed_imported_tasks_render(resolved_path : String?, yaml : YAML::Any, source_map : YamlSourceMap?, source_prefix : String = "") : String
      failure = first_malformed_imported_list(yaml)
      return "[ERROR]: A malformed block was encountered while loading block\n" unless failure
      class_name = failure.tagged ? "#{DATATAG_PREFIX}_AnsibleTaggedList" : "list"
      message = "A malformed block was encountered while loading #{failure.section}: " \
                "The ds (#{failure.repr}) should be a dict but was a <class '#{class_name}'>"
      if origin_path = failure.origin_path
        key = source_prefix.empty? ? origin_path : "#{source_prefix}/#{origin_path}"
        origin_error_render_at(message, resolved_path, source_map, source_map.try(&.at?(key)))
      else
        "[ERROR]: #{message}\n#{unknown_origin_excerpt(failure.repr)}\n\n"
      end
    end

    # The counterfeited traceback for a non-string import_tasks: file:
    # value (StaticImportNonStringFileError), or nil when the context is
    # one whose real traceback frames this render does not cover (role
    # tasks, blocks, nested imports - they load through different
    # helpers.py frames and keep the missing-file render) or the value is
    # not one of the scalars real crashes on. Real reaches path_dwim only
    # through the mapping form's file: argument (the free-form scalar is
    # refused earlier by mod_args), so only that key triggers it.
    private def self.static_import_non_string_file_crash(import_value : YAML::Any, source_prefix : String, role_path : String?, handler : Bool) : String?
      return nil if role_path
      section = if handler && source_prefix.ends_with?("/handlers")
                  :handlers
                elsif !handler && source_prefix.ends_with?("/pre_tasks")
                  :pre_tasks
                elsif !handler && source_prefix.ends_with?("/post_tasks")
                  :post_tasks
                elsif !handler && source_prefix.ends_with?("/tasks")
                  :tasks
                else
                  return nil
                end
      file_yaml = nil
      if dict = import_value.as_h?
        file_yaml = dict["file"]? || dict["_raw_params"]?
      end
      return nil unless file_yaml
      type_name = case file_yaml.raw
                  when Int64, Float64, Bool, Array(YAML::Any), Hash(YAML::Any, YAML::Any)
                    datatag_type_name(file_yaml.raw).split('.').last
                  else
                    return nil
                  end
      static_import_non_string_file_crash_render(type_name, section)
    end

    # Stderr block for a play-level static import's non-string `file:` scalar:
    # real dies uncaught in DataLoader.path_dwim (len() on the tagged scalar),
    # printing "[ERROR]: Unexpected Exception..." + both tracebacks, rc=250
    # (live-verified vs 2.21.6, issues #934/#945/#1122).
    private def self.static_import_non_string_file_crash_render(type_name : String, section : Symbol) : String
      pkg = "/usr/local/lib/python3.13/dist-packages/ansible"
      # A scalar has no len(); a container reaches path_dwim's startswith
      # check instead and dies with AttributeError there (issue #3279).
      container = type_name.ends_with?("List") || type_name.ends_with?("Dict")
      len_event = "object of type '#{type_name}' has no len()"
      startswith_event = "'#{type_name}' object has no attribute 'startswith'"
      event = "Unexpected Exception, this is probably a bug: #{container ? startswith_event : len_event}"
      section_frames = case section
                       when :handlers
                         "  File \"#{pkg}/playbook/play.py\", line 205, in _load_handlers\n" \
                         "    load_list_of_blocks(ds=ds, play=self, use_handlers=True, variable_manager=self._variable_manager, loader=self._loader),\n" \
                         "#{trace_marks(4, 19, 99)}"
                       else
                         line, fn = case section
                                    when :pre_tasks  then {192, "_load_pre_tasks"}
                                    when :post_tasks then {195, "_load_post_tasks"}
                                    else                  {189, "_load_tasks"}
                                    end
                         "  File \"#{pkg}/playbook/play.py\", line #{line}, in #{fn}\n" \
                         "    return self._load(attr, ds)\n" \
                         "#{trace_marks(11, 10, 10)}" \
                         "  File \"#{pkg}/playbook/play.py\", line 184, in _load\n" \
                         "    return load_list_of_blocks(ds=ds, play=self, variable_manager=self._variable_manager, loader=self._loader)\n"
                       end
      String.build do |io|
        io << "[ERROR]: " << event << "\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 663, "cli_executor", "exit_code = cli.run()")
        io << trace_frame(pkg, "cli/playbook.py", 152, "run", "results = pbex.run()")
        io << trace_frame(pkg, "executor/playbook_executor.py", 100, "run", "pb = Playbook.load(playbook_path, variable_manager=self._variable_manager, loader=self._loader)")
        io << trace_frame(pkg, "playbook/__init__.py", 50, "load", "pb._load_playbook_data(file_name=file_name, variable_manager=variable_manager)")
        io << trace_marks(4, 22, 56)
        io << trace_frame(pkg, "playbook/__init__.py", 105, "_load_playbook_data", "entry_obj = Play.load(entry, variable_manager=variable_manager, loader=self._loader, vars=vars)")
        io << trace_frame(pkg, "playbook/play.py", 153, "load", "return p.load_data(data, variable_manager=variable_manager, loader=loader)")
        io << trace_marks(11, 11, 56)
        io << trace_frame(pkg, "playbook/base.py", 178, "load_data", "setattr(self, name, method(name, ds[name]))")
        io << trace_marks(24, 6, 16)
        io << section_frames
        io << "  File \"#{pkg}/playbook/helpers.py\", line 67, in load_list_of_blocks\n"
        io << "    Block.load(\n"
        io << trace_marks(4, 10, 1)
        io << "        b,\n"
        io << trace_marks(8, 0, 2)
        io << "    ...<6 lines>...\n"
        io << "        loader=loader,\n"
        io << trace_marks(8, 0, 14)
        io << "    )\n"
        io << trace_marks(4, 0, 1)
        io << trace_frame(pkg, "playbook/block.py", 88, "load", "return b.load_data(data, variable_manager=variable_manager, loader=loader)")
        io << trace_marks(11, 11, 56)
        io << trace_frame(pkg, "playbook/base.py", 178, "load_data", "setattr(self, name, method(name, ds[name]))")
        io << trace_marks(24, 6, 16)
        io << trace_frame(pkg, "playbook/block.py", 130, "_load_block", "return self._load(attr, ds)")
        io << trace_marks(11, 10, 10)
        io << "  File \"#{pkg}/playbook/block.py\", line 116, in _load\n"
        io << "    return load_list_of_tasks(\n"
        io << "        ds,\n"
        io << "    ...<6 lines>...\n"
        io << "        use_handlers=self._use_handlers,\n"
        io << "    )\n"
        io << trace_frame(pkg, "playbook/helpers.py", 207, "load_list_of_tasks", "include_file = loader.path_dwim(include_target)")
        if container
          io << trace_frame(pkg, "parsing/dataloader.py", 239, "path_dwim", "if given.startswith(os.path.sep) or given.startswith('~'):")
          io << trace_marks(7, 0, 16)
          io << "AttributeError: " << startswith_event << "\n\n"
        else
          io << trace_frame(pkg, "parsing/dataloader.py", 237, "path_dwim", "given = unquote(given)")
          io << trace_frame(pkg, "parsing/quoting.py", 27, "unquote", "if is_quoted(data):")
          io << trace_marks(7, 9, 6)
          io << trace_frame(pkg, "parsing/quoting.py", 22, "is_quoted", "return len(data) > 1 and data[0] == data[-1] and data[0] in ('\"', \"'\") and data[-2] != '\\\\'")
          io << trace_marks(11, 3, 6)
          io << "TypeError: " << len_event << "\n\n"
        end
        io << "The above exception was the direct cause of the following exception:\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 672, "cli_executor", "raise AnsibleError(\"Unexpected Exception, this is probably a bug.\") from ex")
        io << "ansible.errors.AnsibleError: " << event << "\n\n"
      end
    end

    private def self.trace_frame(pkg : String, rel : String, line : Int32, fn : String, source : String) : String
      "  File \"#{pkg}/#{rel}\", line #{line}, in #{fn}\n    #{source}\n"
    end

    private def self.trace_marks(indent : Int32, tildes : Int32, carets : Int32) : String
      " " * indent + ("~" * tildes) + ("^" * carets) + "\n"
    end

    # Stderr block for dynamic include_tasks: non-string `file:`: same uncaught
    # path_dwim TypeError after load+TASK banner, rc=250, no recap (issue #1125).
    # Strategy frame names the running strategy (linear/debug vs free/host_pinned,
    # live-verified vs 2.21.6, issue #1783).
    def self.include_tasks_non_string_file_crash_render(type_name : String, free_strategy : Bool = false) : String
      pkg = "/usr/local/lib/python3.13/dist-packages/ansible"
      container = type_name.ends_with?("List") || type_name.ends_with?("Dict")
      len_event = "object of type '#{type_name}' has no len()"
      startswith_event = "'#{type_name}' object has no attribute 'startswith'"
      event = "Unexpected Exception, this is probably a bug: #{container ? startswith_event : len_event}"
      String.build do |io|
        io << "[ERROR]: " << event << "\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 663, "cli_executor", "exit_code = cli.run()")
        io << trace_frame(pkg, "cli/playbook.py", 152, "run", "results = pbex.run()")
        io << trace_frame(pkg, "executor/playbook_executor.py", 179, "run", "result = self._tqm.run(play=play)")
        io << trace_frame(pkg, "executor/task_queue_manager.py", 403, "run", "play_return = strategy.run(iterator, play_context)")
        if free_strategy
          io << trace_frame(pkg, "plugins/strategy/free.py", 223, "run", "included_files = IncludedFile.process_include_results(\n        host_results,\n    ...<2 lines>...\n        variable_manager=self._variable_manager\n    )")
        else
          io << trace_frame(pkg, "plugins/strategy/linear.py", 241, "run", "included_files = IncludedFile.process_include_results(\n        results,\n    ...<2 lines>...\n        variable_manager=self._variable_manager\n    )")
        end
        io << trace_frame(pkg, "playbook/included_file.py", 196, "process_include_results", "include_file = loader.path_dwim(include_utr.include_file)")
        if container
          io << trace_frame(pkg, "parsing/dataloader.py", 239, "path_dwim", "if given.startswith(os.path.sep) or given.startswith('~'):")
          io << trace_marks(7, 0, 16)
          io << "AttributeError: " << startswith_event << "\n\n"
        else
          io << trace_frame(pkg, "parsing/dataloader.py", 237, "path_dwim", "given = unquote(given)")
          io << trace_frame(pkg, "parsing/quoting.py", 27, "unquote", "if is_quoted(data):")
          io << trace_marks(7, 9, 6)
          io << trace_frame(pkg, "parsing/quoting.py", 22, "is_quoted", "return len(data) > 1 and data[0] == data[-1] and data[0] in ('\"', \"'\") and data[-2] != '\\\\'")
          io << trace_marks(11, 3, 6)
          io << "TypeError: " << len_event << "\n\n"
        end
        io << "The above exception was the direct cause of the following exception:\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 672, "cli_executor", "raise AnsibleError(\"Unexpected Exception, this is probably a bug.\") from ex")
        io << "ansible.errors.AnsibleError: " << event << "\n\n"
      end
    end

    # The native value of an include directive's file path when the
    # playbook wrote it as a non-string YAML literal (`file: 21`), or nil
    # when it was an ordinary string (the common case) or a shape this
    # engine soft-skips. Ansible keeps the literal's own type all the
    # way to the fatal dump it prints when the file is missing
    # (`"include": 21`), so the value has to survive alongside the
    # stringified path the file is actually resolved from.
    private def self.include_file_native_value(merged : Hash(String, YAML::Any)) : JSON::Any?
      file_yaml = merged["_raw_params"]? || merged["file"]?
      return nil unless file_yaml
      case file_yaml.raw
      when Int64, Float64, Bool then JSON::Any.new(file_yaml.raw.as(Int64 | Float64 | Bool))
      when Array                then JSON::Any.new(JSON.parse(file_yaml.to_json).as_a)
      when Hash                 then JSON::Any.new(JSON.parse(file_yaml.to_json).as_h)
      end
    end

    # ModuleArgsParser folds a sibling `args:` mapping into the directive's args
    # before validation (directive wins), so sibling keys validate inline and a
    # file: may come from args: (issue #2921, live-verified vs 2.21.6).
    # Sibling shape is validated here too, as real parses it first.
    private def self.sibling_include_args(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(String, YAML::Any)
      merged = Hash(String, YAML::Any).new
      sibling = task_hash["args"]?
      return merged unless sibling
      if dict = sibling.as_h?
        dict.each { |key, value| merged[key.to_s] = value }
      elsif sibling.raw.nil?
        # Real warns "Ignoring empty task `args` keyword." (a deprecation,
        # cosmetic tier) and loads as if the key were absent.
      elsif (string_value = sibling.as_s?) && starts_and_ends_with_jinja_delimiters?(string_value)
        merged["_variable_params"] = sibling
      else
        raise_include_args_keyword_error(source_file, source_map, source_prefix, source_index)
      end
      merged
    end

    # The directive's own arguments with the sibling `args:` folded in, for
    # include_tasks:/import_tasks: (whose argument set is a plain mapping).
    private def self.include_merged_args(value : YAML::Any, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(String, YAML::Any)
      merged = sibling_include_args(task_hash, source_file, source_map, source_prefix, source_index)
      if dict = value.as_h?
        dict.each { |key, item| merged[key.to_s] = item }
      elsif value.as_s?
        # A free-form include's whole value is its `_raw_params` file.
        merged["_raw_params"] = value
      end
      merged
    end

    # The same merge for include_role:/import_role:, whose arguments were
    # already normalized into a mapping by normalize_include_role_args.
    private def self.include_role_merged_args(role_args : Hash(YAML::Any, YAML::Any), task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(YAML::Any, YAML::Any)
      sibling = sibling_include_args(task_hash, source_file, source_map, source_prefix, source_index)
      return role_args if sibling.empty?
      merged = role_args.dup
      sibling.each do |key, item|
        yaml_key = YAML::Any.new(key)
        merged[yaml_key] = item unless merged.has_key?(yaml_key)
      end
      merged
    end

    # Real's mod_args refusal for a sibling `args:` that is neither a
    # mapping nor a whole template: the args VALUE's own Origin, then the
    # exception's help text after a blank line (live-verified vs 2.21.6).
    private def self.raise_include_args_keyword_error(source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      context = if (path = source_file) && (pos = source_map.try(&.at?("#{task_source_prefix(source_prefix, source_index)}/args"))) && File.file?(path)
                  if json_source_without_positions?(path)
                    "Origin: #{File.expand_path(path)}"
                  else
                    ErrorBlock.origin_context(File.expand_path(path), pos[0], pos[1])
                  end
                end
      node = ErrorBlock::Node.new(
        "The value of the task `args` keyword is invalid.",
        source_context: context,
        help_text: "A mapping or template which resolves to a mapping is required.")
      raise IncludeDirectiveError.new("[ERROR]: " + ErrorBlock.format_event(node))
    end

    # TaskInclude.check_options at LOAD, in source order (unknown options, file
    # presence, apply:). Validates the sibling-args-merged set (issue #2921).
    # Returns nil for non-scalar file: (legacy soft path; real stringifies).
    private def self.validate_task_include_options(action : String, value : YAML::Any, merged : Hash(String, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : String?
      # mod_args refuses a non-string, non-mapping free-form value
      # outright (`import_tasks: 5` - live-verified vs 2.19.11, rc=4).
      unless value.as_h? || value.as_s? || value.raw.nil?
        if type_name = unexpected_meta_param_type(value)
          raise_include_directive_error(
            unexpected_parameter_message(type_name),
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      bad_opts = merged.keys.reject { |key| {"file", "_raw_params", "apply"}.includes?(key) }
      unless bad_opts.empty?
        raise_include_directive_error(
          "Invalid options for #{action}: #{bad_opts.join(",")}",
          true, source_file, source_map, source_prefix, source_index)
      end

      # Real: `if not task.args.get('_raw_params'): task.args['_raw_params']
      # = task.args.pop('file', None)` - an explicit _raw_params wins over
      # file:, and a falsy one (the empty string) falls through to the one
      # the sibling `args:` supplied.
      file_yaml = merged["_raw_params"]?
      file_yaml = nil unless include_arg_truthy?(file_yaml)
      file_yaml ||= merged["file"]?
      unless file_yaml && include_arg_truthy?(file_yaml)
        raise_include_directive_error(
          "No file specified for #{action}",
          true, source_file, source_map, source_prefix, source_index)
      end

      if apply_yaml = merged["apply"]?
        # Real: `apply_attrs and task.action not in C._ACTION_INCLUDE_
        # TASKS` - that set contains only include_tasks variants, so
        # apply: on import_tasks is refused outright even when it IS a
        # dict (live-verified vs 2.19.11).
        is_tasks_include = action.ends_with?("include_tasks")
        if include_arg_truthy?(apply_yaml) && !is_tasks_include
          raise_include_directive_error(
            "Invalid options for #{action}: apply",
            true, source_file, source_map, source_prefix, source_index)
        elsif !apply_yaml.as_h?
          raise_include_directive_error(
            "Expected a dict for apply but got <class '#{include_arg_type_name(apply_yaml)}'> instead",
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      case raw = file_yaml.raw
      when String  then raw
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      when Bool    then python_bool_text(raw)
      end
    end

    # A parse-time task error with source context, in ansible-core's
    # _error_utils.SourceContext layout: "[ERROR]: <msg>", "Origin:
    # <abs path>:<line>:<col>", a blank line, then the two preceding
    # source lines + the target line (right-aligned line-number labels,
    # tabs echoed as spaces) and a caret under the column. Best-effort:
    # without a source position only the [ERROR] line is rendered.
    # Same render as origin_error_render, but pointed at an EXPLICIT
    # source position instead of a task-prefix lookup - for errors whose
    # Origin is a specific sibling KEY inside the task (the `static:`
    # attribute refusal points at the static: line itself, not the task).
    # Public (not private) because RoleLoader's meta/main.yml dependency
    # not-found raise builds its Origin block from the declaring role's
    # meta file, outside this class (issue #12).
    def self.origin_error_render_at(message : String, path : String?, source_map : YamlSourceMap?, pos : YamlSourceMap::Pos?) : String
      String.build do |io|
        io << "[ERROR]: " << message << "\n"
        if path && pos && File.file?(path)
          if json_source_without_positions?(path)
            io << "Origin: " << File.expand_path(path) << "\n"
          else
            line, col = pos
            io << ErrorBlock.origin_context(File.expand_path(path), line, col) << "\n"
          end
        end
        io << "\n"
      end
    end

    # RoleInclude.load's "Invalid role definition." stderr block for a
    # `roles:` entry that is neither a string nor a mapping (issue #2839).
    # Real builds it from the offending VALUE's own tag: untagged values
    # (a null, whose SourceContext.from_value returns None, and a bool,
    # which rides no _AnsibleTagged class) render no excerpt, with the
    # null case dropping the Origin block entirely and the bool case
    # naming itself as <unknown> plus its Python repr; everything else
    # points at the value token. Public because RoleLoader's roles:-entry
    # parser builds the block outside this class.
    def self.role_definition_error_render(entry : YAML::Any, path : String?, source_map : YamlSourceMap?, prefix : String?) : String
      raw = entry.raw
      return "[ERROR]: Invalid role definition.\n" if raw.nil?
      if raw.is_a?(Bool)
        return "[ERROR]: Invalid role definition.\n#{unknown_bool_origin(raw)}\n\n"
      end
      if prefix && source_map && (pos = source_map.at?(prefix))
        return origin_error_render_at("Invalid role definition.", path, source_map, pos)
      end
      if path && File.file?(path) && json_source_without_positions?(path)
        return "[ERROR]: Invalid role definition.\nOrigin: #{File.expand_path(path)}\n\n"
      end
      "[ERROR]: Invalid role definition.\n#{unknown_origin_excerpt(include_role_bad_name_repr(entry))}\n\n"
    end

    # ansible-core's own from_yaml (parsing/utils/yaml.py) tries
    # `json.loads` on the whole file BEFORE its YAML parser, so a task
    # file that parses as JSON (the flow-style `[{...}, {...}]` form some
    # roles ship - ajtalla.kafka) gets ONLY the file-level Origin tag with
    # no per-node line/column. Every task-level error anchored there then
    # renders as the bare path with no :line:col and no excerpt/caret,
    # while the identical error in block-style YAML reports the node
    # position + caret (live-verified vs 2.19.11: the same removed
    # `include:` in a role's main.yaml prints `Origin: <path>` when the
    # file is JSON and `2:3` + caret when it is YAML - issue #880).
    # krikri's libyaml source map records positions for JSON flow style
    # too, so this check replicates real's position loss instead.
    private def self.json_source_without_positions?(path : String) : Bool
      parsed = JSON.parse(File.read(path)) rescue nil
      !parsed.nil?
    end

    # ansible-core's Base._load_vars refuses a non-mapping (non-null)
    # `vars:` on ANY playbook object at load time - the class name in the
    # message is the loading object's own ("Vars in a Task must be
    # specified as a dictionary."), the Origin points at the `vars:` key's
    # VALUE node (the first `-` for a sequence, the scalar start for a
    # scalar), live-verified vs 2.19.11. The source map records value
    # positions, so the direct at? lookup needs no key walk-back; without
    # a mapped position the Origin block is simply omitted.
    private def self.raise_non_dict_vars(kind : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      pos = source_map.try(&.at?("#{prefix}/vars"))
      message = "Vars in a #{kind} must be specified as a dictionary."
      render = pos ? origin_error_render_at(message, source_file, source_map, pos) : "[ERROR]: #{message}\n\n"
      raise NonDictVarsError.new(render)
    end

    # LoopControl's own attribute names. `extended_allitems` and
    # `break_when` are accepted but not acted on (krikri implements
    # neither keyword yet) - real ansible accepts them, so refusing them
    # here would be a divergence of its own.
    LOOP_CONTROL_KEYWORDS = {
      "loop_var", "index_var", "label", "pause", "extended",
      "extended_allitems", "break_when",
    }

    # Validates a task's `loop_control:` mapping the way ansible-core does
    # at task-LOAD time, then assigns the attributes krikri honours. Every
    # refusal here aborts the WHOLE run before the first play banner
    # (rc=4; issue #1768). See LoopControlError for the three messages.
    private def self.parse_loop_control(task : Task, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      return unless task_hash.has_key?("loop_control")

      yaml = task_hash["loop_control"]
      prefix = "#{task_source_prefix(source_prefix, source_index)}/loop_control"
      loop_control = yaml.as_h?
      unless loop_control
        message = "the `loop_control` value must be specified as a dictionary and cannot be a variable itself (though it can contain variables)"
        # A null value carries no tag in real ansible, so its refusal has
        # no Origin even though the source map records a position for the
        # empty node (live-verified vs 2.21.6).
        raise LoopControlError.new(yaml.raw.nil? ? "[ERROR]: #{message}\n\n" : loop_control_error_render(message, source_file, source_map, prefix))
      end

      # Base._validate_attributes runs before any attribute is loaded, so
      # an unknown key wins over a bad value on a known one. The Origin
      # points at the offending KEY, while the source map records the
      # value's start, hence the walk-back on the same line.
      loop_control.each_key do |key|
        key_str = key.to_s
        next if LOOP_CONTROL_KEYWORDS.includes?(key_str)
        pos = key_origin_pos(source_file, source_map.try(&.at?("#{prefix}/#{key_str}")), key_str)
        raise LoopControlError.new(origin_error_render_at(
          "'#{key_str}' is not a valid attribute for a LoopControl",
          source_file, source_map, pos))
      end

      # Base.validate's only parse-time type check: an isa='string'
      # attribute holding a list or a dict. LoopControl declares loop_var,
      # index_var and label that way, in this order, so several bad ones
      # report the first declared. The Python class name is part of
      # ansible's message, hence the two fixed spellings.
      {"loop_var", "index_var", "label"}.each do |attr|
        value = loop_control[attr]?
        next unless value
        next unless value.as_a? || value.as_h?
        raise LoopControlError.new(origin_error_render_at(
          "The field '#{attr}' is supposed to be a string type, however the incoming data structure is a <class '#{datatag_type_name(value.raw)}'>",
          source_file, source_map, source_map.try(&.at?("#{prefix}/#{attr}"))))
      end

      task.loop_var = loop_control["loop_var"]?.try(&.as_s?)
      task.index_var = loop_control["index_var"]?.try(&.as_s?)
      task.loop_label = loop_control["label"]?.try(&.as_s?)
      task.loop_extended = parse_become_value(loop_control["extended"]?) || false
    end

    # CollectionSearch._load_collections (and Task.preprocess_data before it)
    # validates `collections:` with get_validated_value: a scalar is wrapped
    # in a one-item list and every item must be a str, else an
    # AnsibleParserError - "Keyword 'collections' items must be of type
    # 'str', not '<type>'." - refuses the whole run at rc=4. The Origin is
    # Origin.first_tagged_on(item, value, ds): the offending item when the
    # loader tagged it, the list itself for an untagged bool/None item, and
    # the owning mapping for an untagged scalar bool (live-verified vs
    # 2.21.6, issue #2922).
    private def self.validate_collections_keyword(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      validate_str_list_keyword("collections", hash, source_file, source_map, prefix)
    end

    # A handler's listen: is the same list-of-str FieldAttribute as
    # collections:, so real words and places its refusal identically.
    private def self.validate_str_list_keyword(key : String, hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless entry = hash[key]?
      value = entry.raw
      return if value.nil?
      list = value.is_a?(Array)
      items = list ? entry.as_a : [entry]
      items.each_with_index do |item, item_index|
        next if item.raw.is_a?(String)
        message = "Keyword '#{key}' items must be of type 'str', not '#{keyword_native_type_name(item)}'."
        pos = str_list_item_origin(key, source_map, prefix, item, list ? item_index : nil)
        raise KeywordValueTypeError.new(origin_error_render_at(message, source_file, source_map, pos))
      end
    end

    private def self.str_list_item_origin(key : String, source_map : YamlSourceMap?, prefix : String, item : YAML::Any, item_index : Int32?) : YamlSourceMap::Pos?
      return nil unless source_map
      raw = item.raw
      if raw.is_a?(Bool) || raw.nil?
        path = item_index.nil? ? prefix : "#{prefix}/#{key}"
        return source_map.at?(path)
      end
      if item_index
        source_map.at?("#{prefix}/#{key}/#{item_index}") || source_map.at?("#{prefix}/#{key}")
      else
        source_map.at?("#{prefix}/#{key}")
      end
    end

    private def self.keyword_native_type_name(item : YAML::Any) : String
      case item.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Array   then "list"
      when Hash    then "dict"
      when Time    then "date"
      else              "object"
      end
    end

    # ModuleArgsParser resolves the bare module/action key through the task's
    # collection list while the task loads (mod_args._get_action_context).
    # Its loader walks the candidates in list order and records any
    # invalid-reference ValueError into raw_error_list, then prints them all
    # as "Error loading plugin '<action>': <candidate> is not a valid
    # collection reference" warnings even when a later collection resolved
    # the action (live-verified vs 2.21.6, issue #2922). `ansible.legacy` is
    # appended to the scope when neither builtin nor legacy is present,
    # matching CollectionSearch._ensure_default_collection.
    COLLECTION_REF_PATTERN = /\A[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+){2,}\z/

    private def self.warn_invalid_collection_references(action : String, collections : Array(String)?, play : Play, role_path : String?, playbook_dir : String?) : Nil
      return unless collections
      return if action.empty? || action.includes?('.')
      effective = collections.dup
      unless effective.any? { |collection| builtin_or_legacy_collection?(collection) }
        effective << "ansible.legacy"
      end
      effective.each do |collection|
        candidate = "#{collection}.#{action}"
        unless candidate.matches?(COLLECTION_REF_PATTERN)
          ResultDisplay.emit_display_warning("Error loading plugin '#{action}': #{candidate} is not a valid collection reference")
          next
        end
        break if collection_answers_bare_action?(collection, action, play, role_path, playbook_dir)
      end
    end

    private def self.collection_answers_bare_action?(collection : String, action : String, play : Play, role_path : String?, playbook_dir : String?) : Bool
      qualified = "#{collection}.#{action}"
      return true if RuntimePluginRegistry.registered?(qualified) || AVAILABLE_PLUGINS.includes?(qualified)
      if collection == "ansible.builtin"
        return builtin_action_or_module?(action)
      end
      if collection == "ansible.legacy"
        return true if builtin_action_or_module?(action)
        return true if bare_name_with_library_source?(action, role_path, playbook_dir)
        return RuntimePluginRegistry.registered?(action)
      end
      root = play.collection_root_dir || playbook_dir
      collection_ships_module?(collection, action, root) ||
        collection_ships_plugin?(collection, action, root, "action")
    end

    private def self.builtin_action_or_module?(name : String) : Bool
      return true if CollectionIndex.builtin_module?(name) || CollectionIndex.builtin_action_plugin?(name)
      fqcn = "ansible.builtin.#{name}"
      AVAILABLE_PLUGINS.includes?(fqcn) || MODULE_ALIASES.has_key?(name) || MODULE_ALIASES.has_key?(fqcn)
    end

    # Base._load_tags accepts only a list or a single string (`tags: [1]`
    # and `tags: a` are both legal). An int, bool, mapping or explicit null
    # is a plain AnsibleError - "[ERROR]: tags must be specified as a list"
    # on stderr, rc=1 - raised while Base.load walks the attributes, i.e.
    # BEFORE Base.validate's own string check on name:, so an entry with
    # both bad values reports tags (live-verified vs 2.21.6, issue #2922).
    private def self.validate_tags_keyword(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless tags = hash["tags"]?
      case tags.raw
      when Array, String
        return
      end
      message = "tags must be specified as a list"
      render = case raw = tags.raw
               when Nil
                 # A None value carries no tag, and SourceContext.from_value
                 # returns None for None: real prints the [ERROR] line alone.
                 "[ERROR]: #{message}\n"
               when Bool
                 # The loader's bool singletons carry no Origin either, so
                 # real prints "Origin: <unknown>" plus the value's repr.
                 "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(message,
                   source_context: unknown_bool_origin(raw)))
               else
                 origin_error_render_at(message, source_file, source_map, source_map.try(&.at?("#{prefix}/tags")))
               end
      raise KeywordValueTypeError.new(render, 1)
    end

    # Base.validate's only parse-time type check: an isa='string' attribute
    # holding a list or a mapping (a non-string scalar is stringified by
    # to_text, so `name: 1` is legal). name:'s refusal is the parser-error
    # rc=4 shape, its Origin at the value (live-verified vs 2.21.6,
    # issue #2922).
    private def self.validate_name_keyword(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless name = hash["name"]?
      return unless name.raw.is_a?(Array) || name.raw.is_a?(Hash)
      message = "The field 'name' is supposed to be a string type, however the incoming data structure is a <class '#{datatag_type_name(name.raw)}'>"
      raise KeywordValueTypeError.new(
        origin_error_render_at(message, source_file, source_map, source_map.try(&.at?("#{prefix}/name"))))
    end

    # LoopControlError's stderr block: the [ERROR] line plus an Origin at
    # `prefix` when the source map has one. Only non-null values reach
    # here - a null `loop_control:` prints the bare line (see
    # parse_loop_control).
    private def self.loop_control_error_render(message : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : String
      origin_error_render_at(message, source_file, source_map, source_map.try(&.at?(prefix)))
    end

    # The [ERROR] block for a key not on the include-family attribute
    # allowlist (TaskInclude/IncludeRole validation): the message, the
    # invalid_task_attribute_failed suppression line, and an Origin at
    # the offending KEY itself (live-verified vs 2.19.11:
    # ovirt.image-template's `static: no` beside an `import_tasks:` ->
    # Origin at the `static:` column, 173:11 - the source map records
    # the VALUE position, so walk back to the key on the same line, the
    # same walk-back parse_task's own static: handling does). Nil when
    # no source position is known - the exception then renders bare.
    private def self.include_attribute_render(key : String, kind : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : String?
      return nil unless source_map
      message = invalid_attribute_message(key, kind)
      pos = source_map.at?("#{prefix}/#{key}")
      return nil unless pos
      pos = key_origin_pos(source_file, pos, key)
      origin_error_render_at(message, source_file, source_map, pos)
    end

    # The Origin block a core deprecation prints (ansible-core 2.19.11's
    # _error_utils.SourceContext layout minus its [ERROR] line): the Origin
    # tag with the excerpt-and-caret block, or nil when there is no usable
    # source position (including JSON flow-style sources, which real gives
    # only the bare file-level Origin tag - no position, no excerpt).
    private def self.deprecation_origin_block(path : String?, source_map : YamlSourceMap?, pos : YamlSourceMap::Pos?) : String?
      return nil unless path && pos && File.file?(path)
      return "Origin: #{File.expand_path(path)}" if json_source_without_positions?(path)
      line, col = pos
      ErrorBlock.origin_context(File.expand_path(path), line, col)
    end

    private def self.origin_error_render(message : String, path : String?, source_map : YamlSourceMap?, prefix : String) : String
      origin_error_render_at(message, path, source_map, source_map.try(&.at?(prefix)))
    end

    # naturally through parse_tasks -> parse_task -> parse_block_task).

    # parse_block_task's helper - prepends the enclosing block's name to
    # each descendant's block_name_chain, recursing through nested
    # block:/rescue:/always: wrappers so a doubly-nested task's chain
    # reads outermost-first (see Task.block_name_chain). ORIGIN travels
    # with it (nil when the block's name value had no locatable position)
    # so a strict-undefined failure can point the keyword chain's middle
    # link at the block's own `name:` value.
    private def self.prepend_block_name_to_descendants(tasks : Array(Task), name : String, origin : String?) : Nil
      tasks.each do |child|
        child.block_name_chain = [name] + (child.block_name_chain || [] of String)
        child.block_name_chain_origins = [origin] + (child.block_name_chain_origins || [] of String?)
        each_task_child_list(child) { |list| prepend_block_name_to_descendants(list, name, origin) }
      end
    end

    # parse_block_task's helper: fill-the-gap delegate_to: propagation (a child's
    # own wins; nested wrappers inherit the outermost - issue #89). Public: the
    # executor routes dynamically loaded tasks through it (#2327).
    def self.propagate_delegate_to_descendants(tasks : Array(Task), delegate_to : String) : Nil
      tasks.each do |child|
        child.delegate_to = delegate_to if child.delegate_to.nil?
        # A child block's own (possibly just-filled) value is what its
        # own children inherit - an inner block that set its own
        # delegate_to: must override the outer one for its subtree.
        effective = child.delegate_to || delegate_to
        each_task_child_list(child) { |list| propagate_delegate_to_descendants(list, effective) }
      end
    end

    # Real's Play.FieldAttributes (ansible-core 2.21.6). Base._validate_attributes
    # walks the play's keys in source order and refuses the first one that
    # is not here with "'<key>' is not a valid attribute for a Play", rc=4
    # (live-verified vs 2.21.6, issues #2694 and #2695). Keys real accepts
    # but this engine does not otherwise consume (become_exe, diff, no_log,
    # validate_argspec) stay listed: real accepts them, so they must keep
    # parsing as silent no-ops - only a key real itself refuses is rejected.
    PLAY_ATTRIBUTES = Set{
      "any_errors_fatal", "become", "become_exe", "become_flags",
      "become_method", "become_user", "check_mode", "collections",
      "connection", "debugger", "diff", "environment", "fact_path",
      "force_handlers", "gather_facts", "gather_subset", "gather_timeout",
      "handlers", "hosts", "ignore_errors", "ignore_unreachable",
      "max_fail_percentage", "module_defaults", "name", "no_log", "order",
      "port", "post_tasks", "pre_tasks", "remote_user", "roles", "run_once",
      "serial", "strategy", "tags", "tasks", "throttle", "timeout",
      "validate_argspec", "vars", "vars_files", "vars_prompt",
    }

    private def self.validate_play_attributes(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32) : Nil
      hash = yaml.as_h? || return
      hash.each_key do |key|
        key_str = key.to_s
        next if PLAY_ATTRIBUTES.includes?(key_str)
        render = nil
        if source_map && (pos = source_map.at?("#{task_source_prefix("", index)}/#{key_str}"))
          pos = key_origin_pos(source_file, pos, key_str)
          render = origin_error_render_at(
            "'#{key_str}' is not a valid attribute for a Play",
            source_file, source_map, pos)
        end
        raise InvalidPlayAttributeError.new("'#{key_str}' is not a valid attribute for a Play", render)
      end
    end

    # Base.validate's load-time string-type check (called from
    # Play.load_data before any post-validation) refuses a list/dict
    # validate_argspec: with the field's isa type name, before the play
    # ever reaches run time (live-verified vs 2.21.6).
    private def self.validate_play_validate_argspec_type(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32) : Nil
      value = yaml["validate_argspec"]? || return
      return unless value.raw.is_a?(Array(YAML::Any)) || value.raw.is_a?(Hash(YAML::Any, YAML::Any))
      class_name = datatag_type_name(value.raw)
      message = "The field 'validate_argspec' is supposed to be a string type, however the incoming data structure is a <class '#{class_name}'>"
      render = origin_error_render_at(message, source_file, source_map, source_map.try(&.at?("#{index}/validate_argspec")))
      raise InvalidPlayAttributeError.new(message, render)
    end

    # Play._post_validate_validate_argspec's work, done at parse time and
    # deferred to the play loop like the other Play.post_validate failures:
    # resolve the boolean/string keyword to an argument-spec name, require
    # a playbook meta file beside the playbook (Play.<playbook>.meta.yml/
    # .yaml/.json/.meta), load the named spec's options, and synthesize
    # the "Validating arguments against arg spec <name>" task PlayIterator
    # prepends to the setup block.
    private def self.build_play_validate_argspec_task(play : Play, value_yaml : YAML::Any?, explicit_name : String?, source_file : String?, source_map : YamlSourceMap?, index : Int32, playbook_dir : String) : Task?
      return nil unless value_yaml
      raw = value_yaml.raw
      return nil if raw.nil?

      argspec_name : String? = nil
      case raw
      when String
        text = raw
        if text.includes?("{{") || text.includes?("{%")
          vars = parse_time_vars(play, playbook_dir)
          text = VarSubstitutor.new(vars: vars).substitute(text)
        end
        return nil if text.empty?
        argspec_name = text
      when Bool
        return nil unless raw
        argspec_name = play.name if explicit_name && !explicit_name.empty?
      else
        type_name = include_arg_type_name(value_yaml)
        set_validate_argspec_failure(play,
          "validate_argspec must be a boolean or string, not <class '#{type_name}'>",
          value_yaml, source_file, source_map, index)
        return nil
      end

      source_path = source_file
      return nil unless source_path
      candidates = play_meta_candidate_paths(source_path)
      metadata_path = candidates.find { |candidate| File.file?(candidate) }
      argspec_err = argspec_name ? "" : "A play name is required when validate_argspec is True. Alternatively, set validate_argspec to the name of an argument spec."
      metadata_err = metadata_path ? "" : "A playbook meta file is required. Considered:\n  - " + candidates.join("\n  - ")
      unless argspec_err.empty? && metadata_err.empty?
        message = "#{argspec_err}#{argspec_err.empty? ? "" : " "}#{metadata_err}"
        set_validate_argspec_failure(play, message, value_yaml, source_file, source_map, index)
        return nil
      end

      meta_path = metadata_path
      return nil unless meta_path
      spec_name = argspec_name
      return nil unless spec_name
      meta_yaml, meta_source_map = read_play_meta_yaml(meta_path)
      options_yaml = nil.as(YAML::Any?)
      metadata_context = play_meta_context(meta_path, meta_source_map, nil)
      if meta_map = meta_yaml.as_h?
        if specs = meta_map["argument_specs"]?
          metadata_context = play_meta_context(meta_path, meta_source_map, "argument_specs")
          if specs_h = specs.as_h?
            if spec = specs_h[spec_name]?
              if spec_h = spec.as_h?
                metadata_context = play_meta_context(meta_path, meta_source_map, "argument_specs/#{spec_name}")
                options_yaml = spec_h["options"]?
              end
            end
          end
        end
      end

      options_hash = options_yaml.try(&.as_h?)
      unless options_hash
        message = "No argument spec named '#{spec_name}' in #{meta_path}. Minimally expected:\nargument_specs:\n  #{spec_name}:\n    options: {}\n"
        set_validate_argspec_failure(play, message, value_yaml, source_file, source_map, index, metadata_context)
        return nil
      end

      options = Hash(String, JSON::Any).new
      options_hash.each { |key, value| options[key.to_s] = Vault.yaml_value_to_json(value) }
      context = {
        "type"               => JSON::Any.new("play"),
        "name"               => JSON::Any.new(spec_name),
        "argument_spec_name" => JSON::Any.new(spec_name),
        "path"               => JSON::Any.new(meta_path),
      } of String => JSON::Any

      task = Task.new("Validating arguments against arg spec #{spec_name}", Task::VALIDATE_ARGUMENT_SPEC_MODULE)
      task.has_explicit_name = true
      task.validate_argument_spec_auto_name = true
      task.validate_argument_spec_options = options
      task.validate_argument_spec_context = context
      task.validate_argument_spec_spec_file = meta_path
      task.validate_argument_spec_play = true
      # PlayIterator gives the implicit task `always` only when the play
      # itself carries no tags; otherwise its own tags are empty and the
      # play's tags extend onto it (Taggable's extend=True).
      task.tags = play.tags.empty? ? ["always"] : [] of String
      task
    end

    private def self.play_meta_candidate_paths(source_file : String) : Array(String)
      path = File.expand_path(source_file)
      has_yaml_ext = path.ends_with?(".yml") || path.ends_with?(".yaml") || path.ends_with?(".json")
      base = if has_yaml_ext && (dot = path.rindex('.'))
               path[0...dot]
             else
               path
             end
      [".yml", ".yaml", ".json", ""].map { |ext| "#{base}.meta#{ext}" }
    end

    private def self.read_play_meta_yaml(path : String) : {YAML::Any, YamlSourceMap}
      text = begin
        Vault.maybe_decrypt(File.read(path))
      rescue Vault::NoSecretsError
        raise VaultFileError.new(path, "Attempting to decrypt but no vault secrets found.")
      rescue Vault::Error
        raise VaultFileError.new(path, "Decryption failed (no vault secrets were found that could decrypt).")
      end
      UnsafeValues.mark_yaml_text(text, path)
      begin
        {YAML.parse(text), YamlSourceMap.scan(text)}
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(path, text, ex)
      end
    end

    private def self.play_meta_context(meta_path : String, source_map : YamlSourceMap, key : String?) : String
      pos = key.try { |name| source_map.at?(name) }
      pos ||= source_map.nodes_under("argument_specs").first?.try(&.[1])
      if pos
        ErrorBlock.origin_context(File.expand_path(meta_path), pos[0], pos[1])
      else
        ErrorBlock.origin_context(File.expand_path(meta_path), 1, 1)
      end
    end

    private def self.set_validate_argspec_failure(play : Play, message : String, value_yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, index : Int32, inner_context : String? = nil) : Nil
      raw = value_yaml.raw
      outer_context = if raw.is_a?(Bool)
                        unknown_bool_origin(raw)
                      elsif source_file && (pos = source_map.try(&.at?("#{index}/validate_argspec")))
                        ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1])
                      else
                        unknown_origin_excerpt(RoleBoolKeywords.python_repr(value_yaml))
                      end
      inner_context ||= begin
        if source_file && (pos = source_map.try(&.at?(index.to_s)))
          ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1])
        else
          "Origin: <unknown>"
        end
      end
      outer = ErrorBlock::Node.new(KeywordMessage.middle("validate_argspec"), outer_context)
      inner = ErrorBlock::Node.new(message.strip, inner_context)
      play.validate_argspec_failure = outer.with_chain(ErrorBlock::DIRECT_CAUSE, true, inner)
    end

    # block:/rescue:/always: wrapper keys must be Block fields; anything else is
    # refused rc=4, Origin at the key, no suppression line (live-verified vs
    # 2.21.6, issue #2693; become_pass: deliberately excluded). First bad key named.
    private def self.validate_block_attributes(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      allowed = %w[
        name block rescue always when tags vars become become_user
        become_method become_flags become_exe check_mode
        diff ignore_errors ignore_unreachable no_log notify run_once
        any_errors_fatal delegate_to delegate_facts remote_user
        connection environment timeout throttle collections debugger
        module_defaults port
      ]
      task_hash.each_key do |key|
        key_str = key.to_s
        next if allowed.includes?(key_str)
        # A handler block may carry listen: on its DESCENDANTS, never
        # on the wrapper - same refusal, same shape.
        render = nil
        if source_map && (pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{key_str}"))
          pos = key_origin_pos(source_file, pos, key_str)
          render = origin_error_render_at(
            "'#{key_str}' is not a valid attribute for a Block",
            source_file, source_map, pos)
        end
        raise InvalidIncludeAttributeError.new(key_str, "Block", render)
      end
    end

    private def self.parse_block_task(name : String, task_hash : Hash(YAML::Any, YAML::Any), block_yaml : Array(YAML::Any), play : Play, file_dir : String, known_vars : Hash(String, JSON::Any)? = nil, role_path : String? = nil, playbook_dir : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, handler : Bool = false) : Task
      # Block has no `listen` field (only Handler): `listen:` on the block wrapper
      # is a fatal rc=4 refusal, Origin at the key (live-verified vs 2.19.11,
      # issue #807). A plain handler entry's listen: stays valid below.
      validate_block_attributes(task_hash, source_file, source_map, source_prefix, source_index)

      task = Task.new(name, Task::BLOCK_MODULE)

      # Real's Block.load warns for the block's own tags BEFORE it loads
      # the block:/rescue:/always: children, so this cannot ride along
      # with the other keywords at the end of this method.
      if block_tags_yaml = task_hash["tags"]?
        warn_reserved_tagnames(block_tags_yaml, source_file, source_map, "#{task_source_prefix(source_prefix, source_index)}/tags")
      end

      # Make the block's become:/become_user: the ambient default for children
      # (precedence task > block > role > play), save/restored around the child
      # parses so nested blocks inherit their immediate parent's become.
      saved_become = play.become?
      saved_become_expr = play.become_expr
      saved_become_user = play.become_user
      saved_become_flags = play.become_flags
      saved_become_method = play.become_method
      saved_keyword_origins = play.inherited_keyword_origins
      saved_become_invalid = play.become_invalid
      saved_invalid_keywords = play.invalid_keywords
      play.invalid_keywords = layer_invalid_keywords(saved_invalid_keywords, task_hash) do |keyword|
        keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, keyword)
      end
      play.become = resolve_become(task_hash, play)
      if task_hash["become"]?
        play.become_invalid = invalid_bool_keyword_text(task_hash["become"]?)
        play.become_expr = become_expr(task_hash)
      end
      play.become_user = task_hash["become_user"]?.try { |v| safe_yaml_to_string(v) } || play.become_user
      play.become_flags = task_hash["become_flags"]?.try { |v| safe_yaml_to_string(v) } || play.become_flags
      play.become_method = task_hash["become_method"]?.try { |v| safe_yaml_to_string(v) } || play.become_method
      # remote_user: is an inherited FieldAttribute too, so a block-level one
      # reaches every child task that writes none of its own, and real
      # renders it per child as PlayContext's own templating operation
      # (issue #2376: galaxyproject.pulsar's block-level `remote_user: "{{ ...
      # }}"`, whose children a krikri that ignored the block value both
      # connected as the play's user and lost the block a fact read through
      # it prints).
      saved_remote_user = play.remote_user
      play.remote_user = task_hash["remote_user"]?.try { |v| safe_yaml_to_string(v).strip } || play.remote_user
      # port: rides the same ambient-default chain as remote_user: (task >
      # block > play). A block that writes its own value shadows the
      # enclosing scope for its children; an explicit null does not (real's
      # FieldAttribute treats None as unset, so the play value inherits).
      saved_port = play.port
      saved_port_expr = play.port_expr
      saved_port_invalid = play.port_invalid
      saved_port_origin = play.port_origin
      parsed_block_port = PortKeyword.parse(task_hash["port"]?)
      if parsed_block_port.written?
        play.port = parsed_block_port.number
        play.port_expr = parsed_block_port.expr
        play.port_invalid = parsed_block_port.invalid
        play.port_origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "port")
      end
      # A block that writes its OWN become-family keyword shadows the
      # ambient value an enclosing import_tasks: line contributed - its
      # children take the block's value, whose token lives in the same
      # file they do, so the shadowed entry must not label their chains.
      play.inherited_keyword_origins = drop_written_keyword_origins(saved_keyword_origins, task_hash)
      # An unconvertible or templated block-level become: is resolved per
      # child as it runs, labeled at the BLOCK's own value token (issue
      # #1497, #1845) - the child's file holds no such line to scan.
      # become_user:/become_flags: need the same record even for a plain
      # template: a dynamic include's children are parsed from ANOTHER
      # file, so their own keyword scan can never find the block's line,
      # and real prints the read at the block's value token when their
      # play context re-templates the inherited keyword (issue #2107).
      if written = ambient_keyword_origins(task_hash, source_file, source_map, source_prefix, source_index)
        recorded = written.reject { |keyword, _| keyword == "become" && !(play.become_invalid || play.become_expr) }
        unless recorded.empty?
          recorded.each { |keyword, origin| play.record_keyword_origin(keyword, origin) }
        end
      end

      # Same ambient-inheritance pattern as become: above, for the
      # block's own check_mode: (Ansible's precedence task > block
      # > play; a block-level `check_mode: true` simulates every task
      # inside - including command:/shell:, which do not support check
      # mode - and `check_mode: false` forces real execution under
      # --check). Previously never read at all: a block-level
      # `check_mode: false` was skipped under --check and a block-level
      # `check_mode: true` executed for real on an ordinary run, both
      # divergences live-verified against ansible-core 2.19.11. A
      # templated block-level value inherits as the raw expression so
      # resolve_task_check_mode renders it against live vars per task.
      saved_no_log_scope = play.no_log_scope
      play.no_log_scope = written_no_log_scope(task_hash, source_file, source_map, source_prefix, source_index) || saved_no_log_scope

      saved_check_mode = play.check_mode?
      saved_check_mode_expr = play.check_mode_expr
      play.check_mode = parse_optional_bool_or_template(task_hash["check_mode"]?)
      play.check_mode_expr = template_expression(task_hash["check_mode"]?)

      # Same ambient-inheritance pattern for the block's own `diff:`
      # (task > block > play, ansible's inherited FieldAttribute chain).
      # A block that does not write diff: leaves the play's ambient value
      # underneath so its children still inherit it.
      saved_diff_mode = play.diff_mode?
      saved_diff_mode_expr = play.diff_mode_expr
      if task_hash.has_key?("diff")
        block_diff_mode = parse_optional_bool_or_template(task_hash["diff"]?)
        block_diff_mode_expr = template_expression(task_hash["diff"]?)
        unless block_diff_mode.nil? && block_diff_mode_expr.nil?
          play.diff_mode = block_diff_mode
          play.diff_mode_expr = block_diff_mode_expr
        end
      end

      # Same ambient-inheritance pattern for the block's own
      # `ignore_unreachable:` (task > block > play, ansible's inherited
      # FieldAttribute chain). A block that does not write one leaves the
      # play's value as the ambient default underneath; a block that does
      # hands it to every child that lacks its own.
      saved_ignore_unreachable = play.ignore_unreachable?
      if block_ignore_unreachable = task_hash["ignore_unreachable"]?
        play.ignore_unreachable = parse_become_value(block_ignore_unreachable) || false
      end

      # Same ambient-inheritance pattern for the block's own `timeout:`
      # (ansible-core's per-task wall-clock limit; precedence task >
      # block > play, live-verified vs 2.19.11 - a block-level
      # `timeout: 2` fails each child task that runs past it, with the
      # child task's own Origin). nil means "block did not set one",
      # so the play's value stays the ambient default underneath.
      saved_task_timeout = play.task_timeout
      saved_task_timeout_expr = play.task_timeout_expr
      saved_task_timeout_invalid = play.task_timeout_invalid
      saved_task_timeout_origin = play.task_timeout_origin
      block_timeout, block_timeout_expr = parse_timeout_value(task_hash["timeout"]?)
      block_timeout_invalid = invalid_int_keyword_repr(task_hash["timeout"]?)
      play.task_timeout = block_timeout if block_timeout
      play.task_timeout_expr = block_timeout_expr if block_timeout_expr
      if block_timeout || block_timeout_expr || block_timeout_invalid
        play.task_timeout_invalid = block_timeout_invalid
        if block_timeout_invalid
          play.task_timeout_origin = keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "timeout")
        end
      end

      # And for the block's own `throttle:` (same task > block > play
      # precedence): a block that writes one hands it to every child, and
      # the play's value stays the ambient default for a block that does
      # not.
      saved_throttle = play.throttle_value
      block_throttle = sourced_throttle_value(task_hash["throttle"]?, source_file, source_map, source_prefix, source_index)
      play.throttle_value = block_throttle if block_throttle.written?

      # Same ambient-inheritance pattern for the block's own
      # `environment:` (Ansible's precedence task > block > play, per
      # variable). The block's layer is STACKED onto the ambient list
      # rather than replacing it, so a block env merges with the play's
      # instead of clobbering it; a templated string layer stays raw
      # and resolves at execution.
      saved_environment_layers = play.environment_layers
      saved_environment_origins = play.environment_layer_origins
      if block_env = parse_environment_value(task_hash["environment"]?)
        play.environment_layers = saved_environment_layers + [block_env]
        play.environment_layer_origins = saved_environment_origins +
                                         [environment_entry_origins(task_hash["environment"]?, source_file, source_map, task_source_prefix(source_prefix, source_index))]
      end

      # ensure-restore, not fall-through-restore: if a child parse raises
      # (a typed bypass like RemovedActionError rethrown through
      # parse_tasks, or any parse error), the play's become must still be
      # restored - a clobbered play.become would silently leak the
      # block's escalation into every play section parsed AFTER it.
      begin
        block_prefix = "#{task_source_prefix(source_prefix, source_index)}/block"
        # known_vars thread into blocks (a static import inside a block templates
        # its path with them - andock-ci.build), plus the block's own vars: over the
        # ambient context, under the statement's vars:/extra-vars.
        block_known_vars = known_vars ? known_vars.dup : Hash(String, JSON::Any).new
        yaml_vars_hash(task_hash["vars"]?).each { |key, value| block_known_vars[key] = value }
        task.block_tasks = parse_tasks(block_yaml, play, "task in block '#{name}'", file_dir, block_known_vars, role_path: role_path, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: block_prefix, handler: handler)

        if rescue_yaml = task_hash["rescue"]?.try(&.as_a?)
          task.rescue_tasks = parse_tasks(rescue_yaml, play, "task in rescue of block '#{name}'", file_dir, block_known_vars, role_path: role_path, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: "#{task_source_prefix(source_prefix, source_index)}/rescue", handler: handler)
        end

        if always_yaml = task_hash["always"]?.try(&.as_a?)
          task.always_tasks = parse_tasks(always_yaml, play, "task in always of block '#{name}'", file_dir, block_known_vars, role_path: role_path, playbook_dir: playbook_dir, source_file: source_file, source_map: source_map, source_prefix: "#{task_source_prefix(source_prefix, source_index)}/always", handler: handler)
        end
      ensure
        play.become = saved_become
        play.become_expr = saved_become_expr
        play.become_user = saved_become_user
        play.become_flags = saved_become_flags
        play.become_method = saved_become_method
        play.remote_user = saved_remote_user
        play.port = saved_port
        play.port_expr = saved_port_expr
        play.port_invalid = saved_port_invalid
        play.port_origin = saved_port_origin
        play.become_invalid = saved_become_invalid
        play.invalid_keywords = saved_invalid_keywords
        play.inherited_keyword_origins = saved_keyword_origins
        play.check_mode = saved_check_mode
        play.check_mode_expr = saved_check_mode_expr
        play.diff_mode = saved_diff_mode
        play.diff_mode_expr = saved_diff_mode_expr
        play.ignore_unreachable = saved_ignore_unreachable
        play.task_timeout = saved_task_timeout
        play.task_timeout_expr = saved_task_timeout_expr
        play.task_timeout_invalid = saved_task_timeout_invalid
        play.task_timeout_origin = saved_task_timeout_origin
        play.no_log_scope = saved_no_log_scope
        play.throttle_value = saved_throttle
        play.environment_layers = saved_environment_layers
        play.environment_layer_origins = saved_environment_origins
      end

      # Real inherits a block's own scalar `when:` into every task under
      # block:/rescue:/always: - the executor's inherit_when_condition
      # performs that run-time merge - and a child failing its inherited
      # conditional still gets real's two-level [ERROR] chain, with the
      # "caused by" Origin pinned at the BLOCK's when: VALUE token (issue
      # #570). The child's own file holds no `when:` for the executor's
      # locate_conditional_origin to scan (the inherited clause lives one
      # indent level up, on the block itself), so - like the import path's
      # stamp above - the same record the import stamp uses must travel
      # onto the children here, at parse time.
      if (block_when = task_hash["when"]?) && block_when.as_a?.nil? && source_file &&
         (when_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/when")))
        block_when_origin = {File.expand_path(source_file), when_pos[0], when_pos[1]}
        propagate_import_when_origins(task.block_tasks || [] of Task, nil, block_when_origin)
        propagate_import_when_origins(task.rescue_tasks || [] of Task, nil, block_when_origin)
        propagate_import_when_origins(task.always_tasks || [] of Task, nil, block_when_origin)
      end
      # The LIST form carries one position PER clause: real pins the
      # chain's "caused by" Origin on the failing clause's own item line,
      # not on the block's `when:` key the single record above can only
      # name (serlophug.ceph-config's `when: - not containerized_
      # deployment|bool` block, issue #996). The clause->position map is
      # the same one the static-import path builds, and the executor
      # already prefers it over the single inherited record.
      if (block_when_items = task_hash["when"]?.try(&.as_a?)) && source_file
        block_when_prefix = task_source_prefix(source_prefix, source_index)
        block_when_path = File.expand_path(source_file)
        clause_origins = Hash(String, {String, Int32, Int32}).new
        block_when_items.each_with_index do |item, item_idx|
          clause = safe_yaml_to_string(item).strip
          next if clause.empty?
          next unless (pos = source_map.try(&.at?("#{block_when_prefix}/when/#{item_idx}")))
          clause_origins[clause] = {block_when_path, pos[0], pos[1]}
        end
        unless clause_origins.empty?
          propagate_import_when_origins(task.block_tasks || [] of Task, clause_origins, nil)
          propagate_import_when_origins(task.rescue_tasks || [] of Task, clause_origins, nil)
          propagate_import_when_origins(task.always_tasks || [] of Task, clause_origins, nil)
        end
      end

      # Stamp this block's own name onto every descendant's
      # block_name_chain - AFTER the children parse, so a nested block's
      # own stamping (its children carry its name innermost) is already
      # in place and this outer pass prepends on top of it, outermost
      # first. See Task.block_name_chain for why the chain exists. The
      # name VALUE's own position rides along (nil when the source map
      # has no node for it) - the failure chain's middle link points
      # there, not at the child task.
      block_name_origin = nil
      if sf = source_file
        if (nm_pos = source_map.try(&.at?(task_source_prefix(source_prefix, source_index) + "/name"))) && File.file?(sf)
          block_name_origin = ErrorBlock.origin_context(File.expand_path(sf), nm_pos[0], nm_pos[1])
        end
      end
      prepend_block_name_to_descendants(task.block_tasks || [] of Task, name, block_name_origin)
      prepend_block_name_to_descendants(task.rescue_tasks || [] of Task, name, block_name_origin)
      prepend_block_name_to_descendants(task.always_tasks || [] of Task, name, block_name_origin)

      # A block's delegate_to: is inherited by every task nested inside it
      # (block:/rescue:/always:), the child's own delegate_to: winning -
      # Ansible runs and displays them against the delegated host
      # (`ok: [host -> localhost]`). The block Task object itself never
      # executes a module (execute_block only runs its children and
      # flatten_tasks drops the container), so stamping the value on the
      # block too is display-neutral; it exists so a NESTED block's
      # children inherit this block's value through the recursion above.
      if block_delegate = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) }
        task.delegate_to = block_delegate
        propagate_delegate_to_descendants(task.block_tasks || [] of Task, block_delegate)
        propagate_delegate_to_descendants(task.rescue_tasks || [] of Task, block_delegate)
        propagate_delegate_to_descendants(task.always_tasks || [] of Task, block_delegate)
      end

      # Block-level settings gate/apply to the block as a whole; each
      # nested task still evaluates its own when:/tags:/etc in addition.
      parse_common_task_attributes(task, task_hash, play, "Block", source_file, source_map, source_prefix, source_index)
      # A block's own `module_defaults:` - ansible-core's Block inherits
      # Base's module_defaults FieldAttribute, so block scope sits between
      # play and task (live-verified vs 2.21.6: play defaults, the block's
      # entry overriding for every child, then the child's own). Left on
      # the block Task so the apply_module_defaults post-pass folds it
      # into each descendant's effective set exactly like a task-scope one.
      task.module_defaults = parse_module_defaults(task_hash["module_defaults"]?)
      # A block's ignore_errors: is inherited by every task inside block:,
      # rescue: and always: (real resolves it through the parent chain), so a
      # failing rescue task under `ignore_errors: true` is ignored too.
      inherit_ignore_errors(task)
      apply_become_keywords(task, task_hash, play)

      # A block's own `vars:` is inherited by every task nested inside it
      # (Ansible scoping) - was never parsed at all here, so it
      # silently vanished even though TaskExecutor#propagate_role_context
      # already merges enclosing.vars into each nested task, because
      # enclosing.vars was always empty for a block. Found via
      # linux-system-roles/logging's `Check logging inputs` block, which
      # computes `__logging_input_names` at block level for a nested
      # looped task's `when:` to reference.
      # (A block's own `vars:` - inherited by every task nested inside
      # it, Ansible scoping; was never parsed at all here before,
      # found via linux-system-roles/logging's `Check logging inputs`
      # block - is parsed by parse_common_task_attributes above, shared
      # with every other branch.)

      # A block's own `notify:` fires once if any task nested inside it
      # (block/rescue/always) changes, even when none of those nested
      # tasks have a notify: of their own - Ansible's own
      # block-level notify semantics. Never parsed here at all before,
      # so TaskExecutor#execute_block/#execute_block_multi's own
      # block-notify handling had nothing to read regardless. Found via
      # robertdebock.swap's own "Manage swap files." block.
      if notify_yaml = task_hash["notify"]?
        task.notify = notify_yaml.as_s? ? [notify_yaml.as_s] : notify_yaml.as_a.map(&.as_s)
      end

      task
    end

    # TaskInclude/HandlerTaskInclude allowlist (VALID_INCLUDE_KEYWORDS): any other
    # key aborts the run ('X' is not a valid attribute for a TaskInclude, rc=4) -
    # notably become* and notify: (issues #2893). import_* are NOT validated this
    # way (full Task FieldAttributes); consulted only by parse_include_* below.
    TASK_INCLUDE_VALID_KEYWORDS = Set{
      # The include-task keyword set ansible-core 2.21.6 accepts
      # (compatibility surface).
      "action", "args", "collections", "debugger", "ignore_errors",
      "loop", "loop_control", "loop_with", "name", "no_log",
      "register", "run_once", "tags", "timeout", "vars", "when",
      # FQCN forms of the include directive itself, accepted by
      # parse_task's `directive()` helper for "include_tasks" /
      # "include_role". The bare-name skip in validate_include_keys
      # matches the directive key passed in; the FQCN form
      # alongside has to be on the allowlist, otherwise
      # `ansible.builtin.include_tasks:` fails the same way
      # `become:` would. Same for include_role.
      "ansible.builtin.include_tasks", "ansible.builtin.include_role",
      "ansible.legacy.include_tasks", "ansible.legacy.include_role",
      # `with_<lookup>:` keys are legacy loop spellings that
      # Task.preprocess_data rewrites into loop:/loop_with: BEFORE the
      # include allowlist is consulted, so real never sees one in its
      # set difference - any lookup the loader can resolve is accepted
      # however it is spelled (githubixx.ansible_role_wireguard's
      # with_first_found, f5devcentral's with_subelements, ...). The
      # with_* route in allowed_include_key? answers that for every
      # lookup krikri's baked table knows; the names below are the ones
      # roles have hit in practice, listed explicitly so a stale table
      # cannot start rejecting them. An unresolvable name (with_groups:)
      # is not a loop keyword to real at all and stays refused here
      # (issue #2800).
      "with_first_found", "with_items", "with_dict", "with_nested", "with_together",
      "with_sequence", "with_indexed_items", "with_fileglob", "with_file",
      "with_subelements",
      # Everything else a plain Task accepts (delegate_to:, changed_when:,
      # environment:, until:, retries:, connection:, port:, ...) is
      # deliberately absent: real's TaskInclude/IncludeRole allowlist is
      # this set, and accepting one here would run the include where real
      # refuses it (rc 0 vs 4, issue #2893).
    }

    # HandlerTaskInclude's allowlist is TaskInclude's plus `listen:`
    # (handler_task_include.py's own union): a handler's include_tasks:
    # may be notified by topic, an ordinary task's include_tasks: may
    # not.
    HANDLER_TASK_INCLUDE_VALID_KEYWORDS = TASK_INCLUDE_VALID_KEYWORDS | Set{"listen"}

    # Typed whole-run refusal bypassing parse_tasks' per-task rescue (as
    # RemovedActionError does) - otherwise the offending task is silently
    # dropped. Also used for role meta unknown keys (issue #81) and non-attribute
    # wordings (issue #2893).
    class InvalidIncludeAttributeError < OptionalRenderError
      getter key : String
      getter kind : String

      def initialize(@key : String, @kind : String, render : String? = nil, message : String? = nil)
        super(message || "'#{@key}' is not a valid attribute for a #{@kind}", render)
      end
    end

    # Non-mapping `vars:` at any scope: Base._load_vars refuses the whole run
    # rc=4 ("Vars in a <class> must be specified as a dictionary.", Origin at
    # the value; live-verified vs 2.19.11). Carries the rendered stderr block.
    class NonDictVarsError < RenderedError
      def initialize(render : String)
        super(render, fallback: "vars must be a dictionary")
      end
    end

    # loop_control: refusals at task load, rc=4 before any banner (live-verified
    # vs 2.21.6, issue #1768): non-mapping, unknown key, non-string isa fields.
    # Carries the rendered stderr block.
    class LoopControlError < RenderedError
      def initialize(render : String)
        super(render, fallback: "invalid loop_control")
      end
    end

    # Validates include_tasks:/include_role: keys against the allowlist above;
    # offenders abort the whole play (AnsibleParserError, rc=4). Origin is at
    # the task mapping start, not the key (live-verified vs 2.19.11).
    private def self.validate_include_keys(task_hash : Hash(YAML::Any, YAML::Any), kind : String, directive_key : String, source_file : String? = nil, source_map : YamlSourceMap? = nil, task_pos_prefix : String = "") : Nil
      key_strings = task_hash.keys.map(&.to_s)
      illegal = key_strings.reject { |key_str| allowed_include_key?(key_str, directive_key, kind) }
      return if illegal.empty?

      # Ansible raises on the first member of
      # `set(ds.keys()).difference(VALID_INCLUDE_KEYWORDS)`'s iteration order,
      # which is a hash-slot artifact of the KEY SET, not the playbook's own
      # key order (issue #2161: a `become:` + `become_user:` include line is
      # reported as `become_user` by Ansible even though `become:` is written
      # first). One offending key needs no ordering - both sides name it.
      key_str = illegal.size == 1 ? illegal.first : PythonSetOrder.first_rejected(key_strings, illegal)
      # Match Ansible's exact error message so any tooling
      # that greps for it stays compatible, and the user sees a
      # familiar shape pointing them at the offending key. The
      # typed exception (vs a bare `raise "..."`) is what the
      # parse_tasks rescue chain looks for to bypass the
      # graceful-degradation "Skipping task" path.
      render = nil
      if source_map && (pos = source_map.at?(task_pos_prefix))
        render = origin_error_render_at(
          "'#{key_str}' is not a valid attribute for a #{kind}",
          source_file, source_map, pos)
      end
      raise InvalidIncludeAttributeError.new(key_str, kind, render)
    end

    # load_list_of_tasks runs ModuleArgsParser(skip_action_validation=True) first
    # (live-verified vs 2.21.6, issue #2931): a second non-field key beside an
    # include/import directive is a conflicting-action refusal.
    private def self.raise_include_conflicting_action(yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : Nil
      hash = yaml.as_h?
      return unless hash
      # A block dict never reaches mod_args - helpers.py hands it straight to
      # Block.load, whose own attribute validation answers for stray keys.
      return if hash.has_key?("block")
      return unless hash.each_key.any? { |key| INCLUDE_DIRECTIVE_KEYS.includes?(key.to_s) }

      # mod_args resolves an action:/local_action: directive BEFORE walking the
      # keys, so it leads the message by its MODULE name, not `action`
      # (real: "conflicting action statements: debug, include_tasks").
      action = hash["action"]?.try { |value| old_style_directive_action(value) } ||
               hash["local_action"]?.try { |value| old_style_directive_action(value) }

      hash.each do |key, value|
        key_str = key.to_s
        # Field attributes are never action candidates; with_* keys are loop
        # keywords.
        next if NON_ACTION_TASK_KEYS.includes?(key_str)
        include_directive = INCLUDE_DIRECTIVE_KEYS.includes?(key_str)
        next unless include_directive || (!SPECIAL_KEYS.includes?(key_str) && !key_str.starts_with?("with_"))
        if chosen = action
          message = "conflicting action statements: #{chosen}, #{key_str}"
          raise ConflictingActionStatementsError.new(message,
            origin_error_render(message, source_file, source_map,
              task_source_prefix(source_prefix, index)))
        end
        # A stray key written BEFORE the directive is the action itself, so
        # mod_args type-checks its value: `foo: yes` is "unexpected parameter
        # type in action: <class 'bool'>", not a conflict (#parse_task's module
        # walk has the same rule). The directive's own value is left to the
        # include argument validation.
        if !include_directive && (class_name = unexpected_meta_param_type(value))
          message = unexpected_parameter_message(class_name)
          raise MetaActionTypeError.new(origin_error_render(message, source_file, source_map,
            task_source_prefix(source_prefix, index)))
        end
        action = key_str
      end
    end

    # An old-style action:/local_action: directive's module name as mod_args
    # splits it (`<module> [k=v ...]`, or the mapping form's module:), which
    # is what a conflict message names. The raw string is split, never
    # rendered, so a templated name stays literal there too.
    private def self.old_style_directive_action(value : YAML::Any) : String?
      text = value.as_s?
      if text.nil? && (mapping = value.as_h?)
        text = mapping["module"]?.try(&.as_s?)
      end
      return nil unless text
      stripped = text.strip
      return nil if stripped.empty?
      token = stripped[/\A(?:[^\s{]|\{\{.*?\}\})+/]?
      return token if token && !token.empty?
      first = stripped.split(/\s+/, 2)[0]?
      first && !first.empty? ? first : nil
    end

    private def self.allowed_include_key?(key_str : String, directive_key : String, kind : String) : Bool
      # The include directive key itself ("include_tasks",
      # "include_role") is the task's "action" - not a sibling
      # attribute, and not in Ansible's allowlist, so skip
      # it explicitly. Same for "name", which is on the
      # allowlist anyway but the same skip-by-exception would
      # land here; the allowlist check below covers it.
      return true if key_str == directive_key
      # A `with_<lookup>:` key that real's lookup loader can resolve is a
      # legacy loop keyword (with_url:, with_lines:, ...) - accepted on an
      # include the same way loop: is, and converted to a lookup loop at
      # execution time. A name the loader cannot resolve is not a loop and
      # stays an ordinary key, so the include-family attribute validation
      # refuses it (issue #2800: "'with_groups' is not a valid attribute
      # for a TaskInclude").
      return true if key_str.starts_with?("with_") && registered_loop_lookup?(key_str)
      valid_keywords = kind == "HandlerTaskInclude" ? HANDLER_TASK_INCLUDE_VALID_KEYWORDS : TASK_INCLUDE_VALID_KEYWORDS
      valid_keywords.includes?(key_str)
    end

    # Base.validate's only parse-time type check, run after every field
    # loader: an isa='string' attribute holding a list or a dict. Task
    # declares `loop_with:` that way, and the include-family allowlists
    # carry the key, so real aborts the whole run (rc=4) with "The field
    # 'loop_with' is supposed to be a string type, however the incoming
    # data structure is a <class ...>" - the Origin points at the VALUE,
    # not the key (live-verified vs 2.21.6, issue #2893). A scalar value
    # stays legal there: it names a lookup plugin, the legacy
    # `loop_with: <name>` spelling (executing it is issue #2920's job).
    private def self.validate_loop_with_type(task_hash : Hash(YAML::Any, YAML::Any), kind : String, source_file : String?, source_map : YamlSourceMap?, task_pos_prefix : String) : Nil
      value = task_hash["loop_with"]?
      return unless value
      return unless value.as_a? || value.as_h?
      message = "The field 'loop_with' is supposed to be a string type, however the incoming data structure is a <class '#{datatag_type_name(value.raw)}'>"
      render = nil
      if source_map && (pos = source_map.at?("#{task_pos_prefix}/loop_with"))
        render = origin_error_render_at(message, source_file, source_map, pos)
      end
      raise InvalidIncludeAttributeError.new("loop_with", kind, render, message)
    end

    # Parse an include_tasks: task - unlike import_tasks (spliced into the
    # task list at parse time), this is resolved at EXECUTION time: the
    # file path may be templated, when:/tags:/loop: apply to the include
    # Parses an include directive's `apply:` mapping into the include
    # statement's include_apply_* fields. The mapping's own shape (a dict,
    # valid keys, include_tasks-only) has already been validated by
    # validate_task_include_options/validate_include_role_args, so what
    # happens here is exactly what parse_block_task does for a block's own
    # keyword list: resolve the values once, ready for the executor to
    # merge into the tasks the include loads.
    private def self.parse_include_apply(task : Task, apply_yaml : YAML::Any?, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, directive_key : String? = nil) : Nil
      return unless apply_yaml
      args = apply_yaml.as_h? || return

      if given = parse_become_value(args["become"]?)
        task.include_apply_become = given
      end
      if args.has_key?("become")
        task.include_apply_become_written = true
        task.include_apply_become_invalid = invalid_bool_keyword_text(args["become"]?)
        if source_file && source_map && directive_key
          if pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{directive_key}/apply/become")
            task.include_apply_become_origin = {File.expand_path(source_file), pos[0], pos[1]}
          end
        end
      end
      if written_no_log = args["no_log"]?
        origin = nil
        if source_file && source_map && directive_key
          if pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{directive_key}/apply/no_log")
            origin = {File.expand_path(source_file), pos[0], pos[1]}
          end
        end
        task.include_apply_no_log_scope = no_log_scope_for(written_no_log, origin)
      end
      task.include_apply_become_user = args["become_user"]?.try { |v| safe_yaml_to_string(v) }
      task.include_apply_become_flags = args["become_flags"]?.try { |v| safe_yaml_to_string(v) }
      task.include_apply_become_method = args["become_method"]?.try { |v| safe_yaml_to_string(v) }
      task.include_apply_check_mode = parse_optional_bool_or_template(args["check_mode"]?)
      task.include_apply_check_mode_expr = template_expression(args["check_mode"]?)
      if vars_yaml = args["vars"]?.try(&.as_h?)
        vars = Hash(String, JSON::Any).new
        vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true)) }
        task.include_apply_vars = vars
      end
      task.include_apply_when = args["when"]?.try { |v| optional_condition_to_string(v) }
      task.include_apply_when_list = args["when"]?.try { |v| condition_to_list(v) }
      if tags_yaml = args["tags"]?
        task.include_apply_tags = flatten_tag_list(tags_yaml)
        if source_file && source_map && directive_key
          if pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{directive_key}/apply/tags")
            task.include_apply_tags_origin = {File.expand_path(source_file), pos[0], pos[1]}
          end
        end
      end
    end

    private def self.register_from_hash(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : String?
      task_hash["register"]?.try do |v|
        register_value = safe_yaml_to_string(v)
        validate_register_name(register_value, source_file, source_map, task_source_prefix(source_prefix, source_index), v)
        register_value
      end
    end

    private def self.include_vars_value(task_hash : Hash(YAML::Any, YAML::Any)) : Hash(String, JSON::Any)?
      return nil unless vars_yaml = task_hash["vars"]?.try(&.as_h?)
      vars = Hash(String, JSON::Any).new
      vars_yaml.each { |key, value| vars[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true)) }
      vars
    end

    # The loop source of a dynamic include statement, shared by
    # include_tasks:/include_role:: template first, then literal
    # loop:/with_items:/with_list:, a bare scalar with_*, the native
    # legacy keywords, then any other with_<lookup>: source.
    private def self.parse_include_loop_source(task : Task, task_hash : Hash(YAML::Any, YAML::Any)) : Nil
      if template_loop = find_loop_template(task_hash)
        task.loop_template_kind = template_loop[0]
        task.loop_template = template_loop[1]
        task.loop_template_array_wrapped = template_loop[2]
      elsif loop_yaml = task_hash["loop"]?.try(&.as_a?)
        task.loop_items = loop_yaml.map { |item| JSON.parse(item.to_json) }
        task.loop_literal_kind = "loop"
      elsif with_items = task_hash["with_items"]?.try(&.as_a?)
        task.loop_items = with_items.map { |item| JSON.parse(item.to_json) }
        task.loop_items_needs_flatten = true
        task.loop_literal_kind = "with_items"
      elsif with_list = task_hash["with_list"]?
        task.loop_items = parse_with_list_items(with_list)
      elsif with_items_scalar = scalar_with_items_value(task_hash)
        task.loop = [with_items_scalar]
        task.loop_items = task.loop
      elsif parse_native_loop_keywords(task, task_hash)
      elsif generic_lookup = find_generic_lookup_loop(task_hash)
        task.loop_lookup_plugin = generic_lookup[0]
        task.loop_lookup_terms = generic_lookup[1]
        task.loop_lookup_scalar = generic_lookup[2]
      end
    end

    private def self.parse_include_tasks(name : String, task_hash : Hash(YAML::Any, YAML::Any), file_rel : String, play : Play, file_dir : String, include_file_native : JSON::Any? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, handler : Bool = false, merged_args : Hash(String, YAML::Any)? = nil) : Task
      # A handler's include_tasks: is real's HandlerTaskInclude, so its
      # attribute refusals name that class (live-verified vs 2.21.6:
      # `static:` on a handler include_tasks: prints
      # "'static' is not a valid attribute for a HandlerTaskInclude").
      validate_include_keys(task_hash, handler ? "HandlerTaskInclude" : "TaskInclude", "include_tasks", source_file, source_map, task_source_prefix(source_prefix, source_index))

      task = Task.new(name, Task::INCLUDE_TASKS_MODULE)
      task.include_file = file_rel
      task.include_file_native = include_file_native
      task.include_file_dir = file_dir
      # The apply: real honors is the merged one: a sibling
      # `args: {apply: ...}` takes effect on the included tasks exactly
      # like an inline apply: (issue #2921).
      parse_include_apply(task, merged_args.try(&.["apply"]?), source_file, source_map, source_prefix, source_index, written_directive_key(task_hash, "include_tasks"))

      parse_common_task_attributes(task, task_hash, play, handler ? "HandlerTaskInclude" : "TaskInclude", source_file, source_map, source_prefix, source_index)
      apply_become_keywords(task, task_hash, play)

      # register: on the include statement itself - real's TaskInclude
      # carries it like any task and registers the include's own result
      # ({changed, include, include_args}) when the file loads (issue #888);
      # include-family parsers skip parse_task's register: handling.
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)

      if vars = include_vars_value(task_hash)
        task.statement_vars = vars
        # include_tasks: vars: also go to task.vars so the statement's OWN loop:/when:
        # see them (buluma.bitbucket first_found loop) - include_vars propagation
        # alone left its own loop resolving zero items.
        task.vars = vars
      end

      # loop:/with_items: repeats the whole include once per item (unlike
      # import_tasks, which doesn't support loop: at all). with_first_found:
      # is the other real-world combination - githubixx.ansible_role_
      # wireguard's own "Include tasks depending on OS" picks the file
      # itself this way (`include_tasks: {file: "{{ item }}"}` paired
      # with `with_first_found: [...]` candidates) - previously
      # unparsed, so `item` stayed completely unbound and the include's
      # own `{{ item }}" file path rendered to the literal text
      # "undefined", always "file not found". Not the full with_dict/
      # with_nested/etc set a normal task gets - a reasonable scope
      # limit given how rarely those combine with include_tasks in
      # practice.
      parse_include_loop_source(task, task_hash)

      # loop_control.loop_var - expose each item under the custom name
      # (e.g. `mount` instead of `item`), as dev-sec os_hardening does for
      # its per-mountpoint include_tasks loop.
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, source_index)

      # Base.validate runs after the field loaders, so a bad vars:/loop_control:
      # on the same line is reported first (live-verified vs 2.21.6).
      validate_loop_with_type(task_hash, handler ? "HandlerTaskInclude" : "TaskInclude",
        source_file, source_map, task_source_prefix(source_prefix, source_index))

      task
    end

    # Normalizes an include_role:/import_role: directive's value into the
    # module-args mapping Ansible's mod_args produces: a mapping
    # passes through, a bare null becomes {} (so the required-name check
    # fires the way Ansible's does), and a free-form string is parsed as
    # key=value pairs (`include_role: name=testrole` - live-verified vs
    # 2.19.11: Ansible parses the k=v form and runs the named role, while a
    # non-k=v string still yields no usable args and errors on the
    # missing name). Any other shape is mod_args' own refusal -
    # "unexpected parameter type in action: <class ...>", rc=4.
    private def self.normalize_include_role_args(value : YAML::Any, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(YAML::Any, YAML::Any)
      if dict = value.as_h?
        dict
      elsif value.raw.nil?
        Hash(YAML::Any, YAML::Any).new
      elsif string_value = value.as_s?
        args = Hash(YAML::Any, YAML::Any).new
        kv_params, _leftover = parse_inline_kv_params(string_value)
        kv_params.each do |key, val|
          args[YAML::Any.new(key)] = YAML::Any.new(val)
        end
        args
      else
        type_name = unexpected_meta_param_type(value) || "#{DATATAG_PREFIX}_AnsibleTaggedDict"
        raise_include_directive_error(
          unexpected_parameter_message(type_name),
          true, source_file, source_map, source_prefix, source_index)
      end
    end

    # IncludeRole.load validation at LOAD, source order (name, unknown options,
    # *_from:, apply:, rescuable:), rc=4 (live-verified vs 2.19.11). Returns nil
    # for a non-string name (real trips later at role resolution).
    private def self.validate_include_role_args(action : String, role_args : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : String?
      # 1. name/role is required (real: ir._role_name = args.get('name',
      #    args.get('role')) - an explicit null counts as missing, and an
      #    absent name with a present role: alias is fine).
      role_name_yaml = role_args["name"]? || role_args["role"]?
      if role_name_yaml.nil? || role_name_yaml.raw.nil?
        raise_include_directive_error(
          "'name' is a required field for #{action}.",
          true, source_file, source_map, source_prefix, source_index)
      end
      role_name = role_name_yaml.as_s?

      # 2. unknown options are refused, not silently ignored.
      valid_role_args = {"name", "role", "tasks_from", "vars_from", "defaults_from",
                         "handlers_from", "apply", "public", "allow_duplicates",
                         "rolespec_validate", "rescuable"}
      bad_opts = role_args.keys.map(&.to_s).reject { |key| valid_role_args.includes?(key) }
      unless bad_opts.empty?
        # Real joins a frozenset here, so its key order is process-random
        # for 2+ unknown options (live-verified: the same playbook prints
        # both orders across runs); this engine emits the playbook's own
        # key order.
        raise_include_directive_error(
          "Invalid options for #{action}: #{bad_opts.join(",")}",
          true, source_file, source_map, source_prefix, source_index)
      end

      # 3. tasks_from/vars_from/defaults_from/handlers_from must be strings.
      {"tasks_from", "vars_from", "defaults_from", "handlers_from"}.each do |key|
        if value = role_args[key]?
          unless value.as_s?
            raise_include_directive_error(
              "Expected a string for #{key} but got <class '#{include_arg_type_name(value)}'> instead",
              false, source_file, source_map, source_prefix, source_index)
          end
        end
      end

      # 4. apply: must be a mapping, and is only valid on the include
      #    (dynamic) forms - import_role:'s apply: is refused outright.
      if apply_yaml = role_args["apply"]?
        if include_arg_truthy?(apply_yaml) && action.ends_with?("import_role")
          raise_include_directive_error(
            "Invalid options for #{action}: apply",
            true, source_file, source_map, source_prefix, source_index)
        elsif !apply_yaml.as_h?
          raise_include_directive_error(
            "Expected a dict for apply but got <class '#{include_arg_type_name(apply_yaml)}'> instead",
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      # 5. rescuable: is only refused on the include (dynamic) forms when
      #    TRUTHY - real's `if resc_attr` is Python truthiness of the raw
      #    loaded value, so a falsy rescuable (false/0/""/[]) on
      #    import_role: is accepted outright (live-verified vs 2.21.6:
      #    `import_role: {rescuable: true}` refuses, `rescuable: false`
      #    does not). The raise carries obj=data, so it renders WITH an
      #    Origin block, like the apply one above.
      if resc_yaml = role_args["rescuable"]?
        if include_arg_truthy?(resc_yaml) && action.ends_with?("import_role")
          raise_include_directive_error(
            "Invalid options for #{action}: rescuable",
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      role_name
    end

    # Python repr() of a non-string include_role name value - the
    # "<action> : <name>" display name of an unnamed task whose name: is
    # not a string (real's IncludeRole.get_name renders the value with
    # %s, and str() of a list/dict IS repr()). Scalars render bare
    # (str(50) -> "50", str(True) -> "True"), members keep repr's
    # quoting.
    private def self.include_role_bad_name_repr(yaml : YAML::Any?) : String
      return "" unless yaml
      case raw = yaml.raw
      when nil              then "None"
      when Int64, Float64   then raw.to_s
      when Bool             then python_bool_text(raw)
      when String           then "'#{raw}'"
      when Array(YAML::Any) then "[" + raw.map { |item| include_role_bad_name_repr(item) }.join(", ") + "]"
      else
        "{" + yaml.as_h.map { |key, value| "#{include_role_bad_name_repr(key)}: #{include_role_bad_name_repr(value)}" }.join(", ") + "}"
      end
    end

    # The collection scope a role-not-found search-path list shows for a
    # task. ansible-core RESETS each role's collection list to that role's
    # own meta/main.yml `collections:` - roles never inherit the play's -
    # so a task inside a role reports the role's list, and a role that
    # declares none reports NO prefix even when the play sets
    # `collections:` (live-verified vs 2.21.6, for import_role and the
    # runtime include_role alike). RoleLoader keeps the enclosing role's
    # list on the play for the duration of its task-file parse, marking a
    # meta-less role with an empty list rather than nil; nil therefore
    # means "not inside a role", where the play's list applies.
    private def self.role_task_collections(play : Play) : Array(String)
      play.role_meta_collections || play.collections
    end

    # The converted public: of a STATIC import_role: for the preload's
    # play-wide publishing decision - templated values resolve against
    # the play's static vars (real templates them at playbook load).
    private def self.static_import_public(role_args : Hash(YAML::Any, YAML::Any), play : Play) : Bool?
      pub_y = role_args["public"]?
      return nil unless pub_y
      if (pub_s = pub_y.as_s?) && pub_s.includes?("{{")
        nat = VariableSubstitutor::Rerender.whole_span_structured(play.vars, pub_s)
        return RoleBoolKeywords.convert_rendered(nat) if nat
        rendered = begin
          VarSubstitutor.new(vars: play.vars).substitute(pub_s)
        rescue
          pub_s
        end
        return RoleBoolKeywords.convert_rendered(JSON::Any.new(rendered))
      end
      RoleBoolKeywords.convert(pub_y)
    end

    # The position Ansible's role-recursion Origin names for a static
    # import_role: - the role name VALUE it declared, which is the tagged
    # string Role.load re-raises with (live-verified vs 2.21.6). The dict
    # role-definition form carries it on the inner name:/role: value.
    private def self.include_role_name_pos(role_args : Hash(YAML::Any, YAML::Any), action : String, source_prefix : String, source_index : Int32, source_map : YamlSourceMap?) : YamlSourceMap::Pos?
      return nil unless source_map
      base = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
      outer_key = role_args.has_key?("name") ? "name" : "role"
      if inner = role_args[outer_key]?.try(&.as_h?)
        inner_key = inner.has_key?("role") ? "role" : "name"
        source_map.at?("#{base}/#{outer_key}/#{inner_key}") || source_map.at?("#{base}/#{outer_key}")
      else
        source_map.at?("#{base}/#{outer_key}") || source_map.at?(base)
      end
    end

    # The pre-load's cycle raise carries no source context of its own;
    # Ansible's Origin points at the import_role: that re-entered a role
    # whose static expansion is already in flight, so attach it here. A
    # render already attached by a deeper import (and re-raised through
    # this one) wins, like the meta-dependency cycle path.
    private def self.raise_static_import_cycle(ex : RoleDependencyCycleError, role_args : Hash(YAML::Any, YAML::Any), action : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : NoReturn
      if ex.render.nil? && (pos = include_role_name_pos(role_args, action, source_prefix, source_index, source_map))
        ex.render = origin_error_render_at(ex.message.to_s, source_file, source_map, pos)
      end
      raise ex
    end

    private def self.parse_include_role(name : String?, task_hash : Hash(YAML::Any, YAML::Any), action : String, role_args : Hash(YAML::Any, YAML::Any), play : Play, file_dir : String, is_static : Bool = false, source_file : String? = nil, source_map : YamlSourceMap? = nil, source_prefix : String = "", source_index : Int32 = 0, playbook_dir : String? = nil) : Task
      # See parse_include_tasks above for the rationale; import_role:
      # (the is_static branch, also called from this same function) is
      # intentionally NOT validate_include_keys'd, mirroring Ansible's
      # ImportRole inheriting the full Task FieldAttributes. This check
      # only fires for the include_role: shape.
      validate_include_keys(task_hash, "IncludeRole", "include_role", source_file, source_map, task_source_prefix(source_prefix, source_index)) unless is_static

      role_name = validate_include_role_args(action, role_args, source_file, source_map, source_prefix, source_index)
      bad_name_yaml = role_name ? nil : (role_args["name"]? || role_args["role"]?)
      # A dict name/role: is real's dict role-definition form
      # (RoleInclude.load hands a mapping to RoleDefinition): the inner
      # role:/name: is the role name (role: wins, live-verified vs
      # 2.21.6), every other inner key is a role PARAM, and the inner
      # tags:/when: inherit like a roles: entry's. The effective name
      # stays the raw mapping for display ("<action> : {'name': 'r'}").
      dict_name_params = nil
      dict_name_tags = [] of String
      dict_name_when = nil
      if bad_name_yaml && (inner = bad_name_yaml.as_h?)
        inner_name = inner["role"]? || inner["name"]?
        directive_prefix_dn = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
        name_path_dn = role_args.has_key?("name") ? "#{directive_prefix_dn}/name" : "#{directive_prefix_dn}/role"
        # RoleDefinition._load_role_name refuses a missing, null or
        # non-string inner name with rc=1 (AnsibleError, not the
        # parser-error 4 of the Invalid role definition above) - the
        # Origin points at the name: VALUE.
        if inner_name.nil? || inner_name.raw.nil? || !(inner_name_str = inner_name.as_s?)
          pos = source_map.try(&.at?(name_path_dn)) || source_map.try(&.at?(directive_prefix_dn))
          render = origin_error_render_at("role definitions must contain a role name", source_file, source_map, pos)
          raise DictRoleDefinitionError.new(render)
        end
        role_name = inner_name_str.as(String)
        params = Hash(String, JSON::Any).new
        inner.each do |k, v|
          ks = k.to_s
          next if ks == "role" || ks == "name"
          if ks == "tags"
            dict_name_tags = v.as_a?.try(&.map { |e| safe_yaml_to_string(e) }) || [] of String
            next
          end
          if ks == "when"
            dict_name_when = safe_yaml_to_string(v)
            next
          end
          params[ks] = Vault.yaml_value_to_json(v)
        end
        dict_name_params = params
        bad_name_yaml = nil
      end
      if bad_name_yaml
        # name/role is present but NOT a string (an absent or null value
        # raised inside validate_include_role_args already): real's
        # IncludeRole.load only requires the KEY to exist - the type check
        # happens later, in RoleInclude.load's "Invalid role definition.",
        # with the VALUE's own Origin (issue #761, live-verified vs
        # 2.19.11). A STATIC import_role: resolves the role during
        # playbook load, so the refusal is the usual load-time abort here
        # (rc=4, no play banner); a dynamic include_role: only reaches
        # RoleInclude.load at RUN time - after its task banner has printed
        # - so the task is built with the raw value (see
        # include_role_nonstring_name) and the executor aborts the run
        # there, the way real's escaped exception does.
        name_key = role_args.has_key?("name") ? "name" : "role"
        directive_prefix = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
        if is_static
          # A bool name carries no tagged origin in real (its YAML tag
          # is dropped, so the render is the bare "<unknown>" + value -
          # live-verified vs 2.21.6); every other bad shape points at
          # the value token.
          if bad_name_yaml.raw.is_a?(Bool)
            render = "[ERROR]: Invalid role definition.\n#{unknown_bool_origin(bad_name_yaml.raw.as(Bool))}\n\n"
            raise IncludeDirectiveError.new(render)
          end
          bad_name_pos = source_map.try(&.at?("#{directive_prefix}/#{name_key}")) || source_map.try(&.at?(directive_prefix))
          raise IncludeDirectiveError.new(origin_error_render_at("Invalid role definition.", source_file, source_map, bad_name_pos))
        end
      end

      # A STATIC import_role:'s <subdir>_from: is resolved at parse time -
      # a file that does not exist refuses the WHOLE playbook the way
      # real does (see RoleTasksFromFileError's own comment for the
      # exact shape). Only when the argument is actually written: a role
      # with no tasks/main.yml at all loads as an empty task list, both
      # here and in real. A templated value is left for the runtime load
      # (real resolves it against the import's static vars; a value that
      # templates to nothing fails there, not here).
      if is_static
        # A static import with a non-string name raised above, so the
        # name here is always a real string.
        static_role_name = role_name.as(String)
        static_tasks_from = role_args["tasks_from"]?.try(&.as_s)
        # Real's Role._load_role_yaml fails the role compile for EVERY
        # *_from: naming a file the role lacks, not just tasks_from:,
        # and a static import is compiled at playbook load.
        {"tasks", "defaults", "vars", "handlers"}.each do |subdir|
          from = role_args["#{subdir}_from"]?.try(&.as_s)
          next if from.nil?
          if from.includes?("{{")
            # A templated *_from: renders against the play's static
            # vars at compile time in real (get_block_list templates
            # _from_files) - an undefined variable refuses the whole
            # playbook there (rc=1, Origin at the value), not a
            # runtime "tasks/undefined" miss.
            rendered_from = begin
              VarSubstitutor.new(vars: play.vars).substitute(from, strict: true)
            rescue ex : UndefinedVariableError
              msg_f = ex.message || "undefined"
              pos_f = source_map.try(&.at?("#{task_source_prefix(source_prefix, source_index)}/#{action}/#{subdir}_from"))
              raise StaticImportRoleUndefinedError.new(msg_f, origin_error_render_at(msg_f, source_file, source_map, pos_f))
            end
            if rendered_from.includes?("{{") || rendered_from.strip == "undefined" || rendered_from.strip.empty?
              first_var_f = from.match(/\{\{\s*([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1]) || from
              msg_f = "'#{first_var_f}' is undefined"
              pos_f = source_map.try(&.at?("#{task_source_prefix(source_prefix, source_index)}/#{action}/#{subdir}_from"))
              raise StaticImportRoleUndefinedError.new(msg_f, origin_error_render_at(msg_f, source_file, source_map, pos_f))
            end
            next
          end
          # The file has to be missing under EVERY root the role itself
          # resolves from before real refuses the run - the role-relative
          # check alone would falsely refuse a role-file import whose
          # target only resolves from the playbook dir (issue #742's
          # shape, with an explicit tasks_from: added).
          message = RoleLoader.role_from_file_missing_message(static_role_name, file_dir, subdir, from, play.collections, play.default_collection)
          # `role_from_file_missing_message` answers nil both when the role
          # does not resolve from this root and when the file is present,
          # so the two cases are separated with role_exists? - the refusal
          # needs the file absent from every root that DOES resolve the
          # role, and present in none.
          present_somewhere = !message && RoleLoader.role_exists?(static_role_name, file_dir, play.collections, play.default_collection)
          if playbook_dir
            root_message = RoleLoader.role_from_file_missing_message(static_role_name, playbook_dir, subdir, from, play.collections, play.default_collection)
            message ||= root_message
            present_somewhere ||= !root_message && RoleLoader.role_exists?(static_role_name, playbook_dir, play.collections, play.default_collection)
          end
          raise RoleTasksFromFileError.new(message) if message && !present_somewhere
        end
        if static_tasks_from && !static_tasks_from.includes?("{{")
          # Real compiles the whole static import tree at playbook-load
          # time, ignoring when:, so a removed `include:` in the role (or
          # in anything it statically imports) refuses the run here, not
          # at runtime - see preload_static_import_role. The search uses
          # the PLAYBOOK dir, not the parsed file's dir: an import_role:
          # inside a role's own tasks file names roles relative to the
          # playbook (issue #742's sgaunet.devbox -> sgaunet.gh_role_
          # installer chain), and resolving against the tasks dir found
          # nothing, which silently disabled the whole preload for it.
          # vars_from: travels so the preload sees exactly the vars file
          # the import names (see its own comment for why that matters
          # beyond the refusal check).
          begin
            RoleLoader.preload_static_import_role(static_role_name, play, playbook_dir || file_dir, static_tasks_from,
              handlers_from: role_args["handlers_from"]?.try(&.as_s),
              vars_from: role_args["vars_from"]?.try(&.as_s),
              defaults_from: role_args["defaults_from"]?.try(&.as_s),
              public: static_import_public(role_args, play))
          rescue ex : RoleDependencyCycleError
            raise_static_import_cycle(ex, role_args, action, source_file, source_map, source_prefix, source_index)
          end
        elsif static_tasks_from.nil?
          begin
            RoleLoader.preload_static_import_role(static_role_name, play, playbook_dir || file_dir, nil,
              handlers_from: role_args["handlers_from"]?.try(&.as_s),
              vars_from: role_args["vars_from"]?.try(&.as_s),
              defaults_from: role_args["defaults_from"]?.try(&.as_s),
              public: static_import_public(role_args, play))
          rescue ex : RoleDependencyCycleError
            raise_static_import_cycle(ex, role_args, action, source_file, source_map, source_prefix, source_index)
          end
        end
      end

      # Real converts include_role:'s own boolean keywords (public,
      # allow_duplicates, rolespec_validate, rescuable) before it resolves the role,
      # in that order, and a value that is not a bool fails the task
      # (the executor's own path, before the role lookup). Checked last
      # so every other argument error is reported first, exactly like
      # real (live-verified vs 2.19.11). A STATIC import_role: gets the
      # same check at load time instead - see its own parse branch.
      if (bool_failure = RoleBoolKeywords.failure(role_args))
        if source_map && (pos = source_map.at?("#{task_source_prefix(source_prefix, source_index)}/#{action}/#{bool_failure.keyword}"))
          bool_failure.origin = pos
        end
      end

      # helpers.py refuses a looped import_role: right after
      # IncludeRole.load (so missing-name/bad-option refusals above
      # still win) but BEFORE the bool keywords convert in
      # post_validate (a bad public: loses to the loop refusal -
      # live-verified vs 2.21.6).
      if is_static && task_hash_has_loop?(task_hash)
        raise_static_import_loop_error("import_role", source_file, source_map, task_source_prefix(source_prefix, source_index))
      end

      # Real IncludeRole.get_name: an unnamed include_role/import_role is
      # displayed as "<action> : <role name>" - with the action AS
      # WRITTEN (live-verified vs 2.19.11: `ansible.builtin.include_role:`
      # with no name: shows "TASK [ansible.builtin.include_role : ic]",
      # not the bare "include_role"). A non-string name still renders its
      # value the way Python's %s would (get_name runs before the
      # role-definition refusal - the banner prints first).
      display_name = name || if dict_name_params
        "#{action} : #{include_role_bad_name_repr(role_args["name"]? || role_args["role"]?)}"
      else
        "#{action} : #{role_name || include_role_bad_name_repr(bad_name_yaml)}"
      end
      task = Task.new(display_name, Task::INCLUDE_ROLE_MODULE)
      task.is_static_import = is_static
      task.has_explicit_name = !name.nil?
      task.written_action = action
      task.include_role_bool_failure = bool_failure
      # Converted public:/allow_duplicates: ride the task (see the
      # property comments); a dict name's inner tags:/when: inherit
      # like a roles: entry's, and its other keys are role params the
      # executor merges UNDER the statement's own vars: (and over the
      # role's own vars - real's get_vars order).
      {"public", "allow_duplicates"}.each do |keyword|
        next unless (kw_yaml = role_args[keyword]?)
        if (kw_str = kw_yaml.as_s?) && kw_str.includes?("{{")
          if keyword == "public"
            task.include_role_public_tmpl = kw_str
          else
            task.include_role_allow_duplicates_tmpl = kw_str
          end
        elsif !(converted = RoleBoolKeywords.convert(kw_yaml)).nil?
          if keyword == "public"
            task.include_role_public = converted
          else
            task.include_role_allow_duplicates = converted
          end
        end
      end
      task.dict_role_params = dict_name_params
      task.dict_role_tags = dict_name_tags.empty? ? nil : dict_name_tags
      task.dict_role_when = dict_name_when
      task.include_role_name = role_name
      task.include_role_nonstring_name = bad_name_yaml ? Vault.yaml_value_to_json(bad_name_yaml) : nil
      # The raw include_role: args, kept for the registered include result's
      # `include_args` (rendered there - see Task#include_role_args).
      task.include_role_args = begin
        args = Hash(String, JSON::Any).new
        role_args.each { |key, value| args[key.as_s? || key.to_s] = Vault.yaml_value_to_json(value) }
        args
      end
      task.include_role_dir = file_dir
      task.include_role_tasks_from = role_args["tasks_from"]?.try(&.as_s)
      task.include_role_vars_from = role_args["vars_from"]?.try(&.as_s)
      task.include_role_defaults_from = role_args["defaults_from"]?.try(&.as_s)
      task.include_role_handlers_from = role_args["handlers_from"]?.try(&.as_s)
      task.include_role_collections = role_task_collections(play)
      task.include_role_default_collection = play.default_collection
      # The role-name value's own source position - the runtime
      # role-not-found failure's Origin points there (not at the task's
      # first key), live-verified vs 2.19.11. The source map only has a
      # `name` entry for the mapping form - a k=v string form
      # (`include_role: name=...`) has no `name` KEY at all, and real
      # points at the k=v string's FIRST char there (install.yml:2:17 for
      # `include_role: name=...`, still :17 for `tasks_from=x name=...`),
      # so fall back to the value's own position when the name path is
      # unmapped - same fallback the static import_role raise uses.
      if source_map
        directive_prefix = "#{task_source_prefix(source_prefix, source_index)}/#{action}"
        name_path = "#{directive_prefix}/#{role_args.has_key?("name") ? "name" : "role"}"
        if pos = source_map.at?(name_path) || source_map.at?(directive_prefix)
          task.include_role_name_origin = pos
        end
      end

      if vars = include_vars_value(task_hash)
        task.include_role_vars = vars
      end

      # register: on the include statement itself - real's IncludeRole
      # carries it like any task and registers the include's own result
      # ({changed, include_args}) when the role loads (issue #888);
      # include-family parsers skip parse_task's register: handling.
      task.register = register_from_hash(task_hash, source_file, source_map, source_prefix, source_index)
      parse_include_apply(task, role_args["apply"]?, source_file, source_map, source_prefix, source_index, action)

      parse_common_task_attributes(task, task_hash, play, "IncludeRole", source_file, source_map, source_prefix, source_index)
      apply_become_keywords(task, task_hash, play)

      # The statement's own delegate_to: is a parent-inherited attribute for
      # every task the role loads - and only a STATIC import_role: may carry
      # one at all: real refuses the dynamic form with "'delegate_to' is not
      # a valid attribute for a IncludeRole" (live-verified vs 2.21.6), so
      # only the static branch reads it (issue #2327).
      task.delegate_to = task_hash["delegate_to"]?.try { |v| safe_yaml_to_string(v) } if is_static

      # A STATIC import_role:'s own `when:` clause positions, recorded the
      # same way import_tasks: records them (see try_parse_import_tasks):
      # real evaluates the import's clauses before each task the role
      # contributes, and a failing one labels the conditional-failure
      # chain's "caused by" Origin at the import line's value token in the
      # IMPORTING file - the role's own files hold no such clause to
      # locate (issue #1231). The runtime role load copies these onto
      # every included task.
      if is_static && source_file && source_map && task.when_condition
        origin_prefix = task_source_prefix(source_prefix, source_index)
        origin_path = File.expand_path(source_file)
        import_when_origins = nil
        if (when_yaml = task_hash["when"]?) && (when_items = when_yaml.as_a?)
          parsed_origins = Hash(String, {String, Int32, Int32}).new
          when_items.each_with_index do |item, item_idx|
            clause = safe_yaml_to_string(item).strip
            next if clause.empty?
            next unless (pos = source_map.at?("#{origin_prefix}/when/#{item_idx}"))
            parsed_origins[clause] = {origin_path, pos[0], pos[1]}
          end
          import_when_origins = parsed_origins unless parsed_origins.empty?
        elsif (when_pos_scalar = source_map.at?("#{origin_prefix}/when"))
          import_when_origins = {task.when_condition.as(String) => {origin_path, when_pos_scalar[0], when_pos_scalar[1]}}
        end
        task.imported_when_origins = import_when_origins if import_when_origins
      end

      if !find_loop_template(task_hash) && (loop_scalar = task_hash["loop"]?.try(&.as_s?))
        # A BARE (no {{ }}) scalar loop: source - real TEMPLATES it (a
        # bare word renders as itself) and then type-fails: "The `loop`
        # value must resolve to a 'list', not 'str'." (probed vs 2.19.11
        # 2026-10-10). Routing it through the runtime template resolver
        # gives exactly that shape (the resolver's non-list typing).
        task.loop_template_kind = "loop"
        task.loop_template = loop_scalar
      else
        parse_include_loop_source(task, task_hash)
        if source_map && (loop_yaml = task_hash["loop"]?.try(&.as_a?))
          loop_prefix = "#{task_source_prefix(source_prefix, source_index)}/loop"
          item_origins = loop_yaml.map_with_index { |_, i| source_map.at?("#{loop_prefix}/#{i}") }
          task.include_role_loop_item_origins = item_origins.compact if item_origins.all?
        end
      end

      # loop_control on the include/role statement itself: the same
      # load-time validation and attribute assignment as any other task.
      parse_loop_control(task, task_hash, source_file, source_map, source_prefix, source_index)

      validate_loop_with_type(task_hash, "IncludeRole",
        source_file, source_map, task_source_prefix(source_prefix, source_index))

      task
    end

    # Parses an ad-hoc `-a` string: a valid JSON-object string is used directly
    # (nested types kept); anything else falls through to the playbook bare-string
    # rules (command family verbatim + specials, others free-form k=v) - invalid
    # JSON is NOT errored (live-verified vs 2.19.11). The JSON path is the only
    # way dict-shaped args (argv/responses/namespaces) reach ad-hoc runs.
    def self.parse_adhoc_params(module_name : String, raw_args : String) : Hash(String, String)
      params = Hash(String, String).new
      return params if raw_args.empty?

      stripped = raw_args.strip
      json_object = stripped.starts_with?("{") ? (JSON.parse(stripped) rescue nil).try(&.as_h?) : nil
      if json_object
        json_object.each do |key, value|
          params[key] = stringify_json_scalar(value)
        end
      elsif RAW_COMMAND_MODULES.includes?(module_name)
        # Ad-hoc `-a` strings go through the same mod_args → parse_kv →
        # split_args path as playbook task free-form strings in
        # Ansible, so the line-continuation strip applies here too.
        cmd, special = extract_command_special_params(strip_line_continuation_tokens(raw_args))
        # Same empty-free-form rule as TaskExecutor.drop_empty_free_form_
        # command (which the ad-hoc Task never reaches - only raw: marks
        # module_args_string_form): real's parse_kv adds no command key
        # when the string is empty (`-m command -a 'creates=/x'`), so the
        # required_one_of gate sees no command source at all.
        params["cmd"] = cmd unless cmd.empty?
        special.each { |key, value| params[key] = value }
      else
        # Same "_raw_params" rule as the playbook-task string branch of
        # #parse_module_params below: only when leftover non-kv tokens
        # exist, never for a fully key=value string.
        kv_params, raw_leftover = parse_inline_kv_params(raw_args)
        kv_params.each { |key, value| params[key] = value }
        params["_raw_params"] = raw_leftover if raw_leftover
      end

      # `that=<condition>` on an ad-hoc `-a` string is a single bare
      # condition string, same shape Ansible accepts for assert:'s
      # `that:` - but AssertPlugin (see plugins/assert.cr) always expects
      # the JSON-array-encoded form #parse_module_params's own yaml.as_h?
      # branch produces for a playbook task, not a raw string. Without
      # this, `ansible host -m assert -a 'that="1 == 1"'` crashed outright
      # (Array(String).from_json on a bare "1 == 1" - "Expected
      # BeginArray but was Int"). The JSON-object path above already
      # leaves a list-valued `that` as a JSON array, so only a
      # string-valued one needs wrapping here.
      if module_name.split('.').last == "assert" && (that = params["that"]?) && !that.starts_with?("[")
        params["that"] = [that].to_json
      end

      params
    end

    # Stringifies one value of a JSON-object `-a` string for the
    # String-valued #parse_adhoc_params map, mirroring
    # #stringify_value's scalar semantics (every plugin reads String
    # values off task.params) while preserving nested structure the
    # way plugins already decode it: dicts/lists are JSON-encoded -
    # the same convention the playbook-side set_fact:/assert:/
    # mysql_query handling uses, which each plugin's own
    # JSON.parse/leading-bracket decoding expects (expect's
    # `responses:`, command's `argv:`) - and JSON scalars keep their
    # types through that encoding rather than being stringified.
    private def self.stringify_json_scalar(value : JSON::Any) : String
      case value.raw
      when String  then value.as_s
      when Int64   then value.as_i64.to_s
      when Float64 then value.as_f.to_s
      when Bool    then python_bool_text(value.as_bool)
      when Nil     then ""
      else              value.to_json
      end
    end

    # docker_container's list-typed options (`command`, `entrypoint`,
    # `volumes`, `ports`/`published_ports`, and the list form of the
    # dict-typed `env` / `labels`) travel JSON-encoded rather than on
    # the generic comma-joined wire, because a comma inside one element
    # is meaningful there - see #parse_module_params.
    DOCKER_CONTAINER_LIST_PARAMS = {"docker_container"}
    DOCKER_CONTAINER_LIST_KEYS   = %w[
      command entrypoint volumes ports published_ports env labels tmpfs
      exposed_ports expose exposed capabilities cap_drop devices dns_servers
      dns_opts dns_search_domains groups links security_opts ulimits
      volumes_from device_cgroup_rules env_file sysctls storage_opts etc_hosts
      log_options log_opt mounts networks device_read_bps device_write_bps
      device_read_iops device_write_iops device_requests
    ]
    # containers.podman.podman_container's list-typed options (plus the raw
    # `command:`) keep their YAML list shape under the whole-value literal
    # marker: the generic comma-joined wire would fuse an argv/volume/env
    # member containing a comma into two entries (and a list `command:` into
    # one string that PodmanModuleParams then whitespace-splits instead of
    # passing as argv). PodmanContainerPlugin decodes the marker back.
    PODMAN_CONTAINER_LIST_PARAMS = {"podman_container"}
    PODMAN_CONTAINER_LIST_KEYS   = %w[
      attach cap_add cap_drop capabilities cmd_args command device
      device_read_bps device_read_iops device_write_bps device_write_iops
      dns dns_search dns_search_domains dns_servers env_file env_files
      expose exposed exposed_ports gidmap group_add groups hooks_dir mount
      mounts net network network_alias network_aliases network_mode ports
      preserve_fd publish published published_ports quadlet_options requires
      secrets security_opt uidmap ulimit ulimits unsetenv volume volumes
      volumes_from
    ]

    # The docker_container list wire: a list whose members are all
    # scalars keeps the historical stringify-then-JSON form, while a
    # list with dict/nested members (mounts:, networks:,
    # device_*_bps:) travels as its native JSON - stringifying those
    # would crush each dict to its to_s text (issue #2529).
    private def self.docker_container_list_wire(items : Array(YAML::Any)) : String
      if items.any? { |item| item.raw.is_a?(Hash) || item.raw.is_a?(Array) }
        YAML::Any.new(items).to_json
      else
        items.map { |item| stringify_value(item) }.to_json
      end
    end

    # Whether the YAML-octal rescue for an integer mode:/directory_mode:
    # literal should fire for this module. The rescue exists for the
    # permission-style modules whose argspec declares the option
    # `type: raw` (file/copy/template...) - those reinterpret the int
    # through `'%04o'` as a permission. A module whose `mode` is an
    # ordinary typed option must keep the int's DECIMAL text instead:
    # async_status's `mode` is a str-typed choices param (status/cleanup),
    # and real ansible-playbook's invalid-choice error for
    # `async_status: mode: 36` echoes "got: 36" - the unconditioned octal
    # wire made krikri report "got: 044" there (issue #759). A module the
    # argspec table doesn't know keeps the old always-convert behavior, so
    # a table coverage gap can't newly corrupt a real permission mode.
    private def self.mode_octal_rescue_applies?(module_name : String, option : String) : Bool
      spec_type = ArgspecValidator.option_type(module_name, option)
      return true unless spec_type
      spec_type == "raw"
    end

    # The argspec types whose checker REPLACES a non-string YAML container
    # with Python's str()/repr() of it before the module body runs
    # (validation.py: check_type_str goes through to_native, whose
    # nonstring strategy is 'simplerepr'; check_type_path delegates to it),
    # so the module - or its action plugin - really operates on that text.
    SCALAR_CONVERTING_OPTION_TYPES = {"str", "path"}

    # The argspec types whose checker REJECTS a non-string YAML container
    # outright, so the task fails on the container's own type/repr and the
    # module body never runs (validation.py's check_type_int/float/bool/
    # dict and the two callables AnsibleModule registers by name).
    SCALAR_REJECTING_OPTION_TYPES = {"int", "int_callable", "float", "bool", "dict", "str_no_conversion"}

    # Wire for a non-string container under a SCALAR-typed option, else nil.
    # Real's checker runs first (live-verified vs 2.21.6): str/path keep the
    # Python str() repr (goes on the wire); int/float/bool/dict fail with the
    # container's type/repr - that rides NON_STRING_PARAM_PREFIX (issue #2661).
    private def self.scalar_option_container_wire(module_name : String, option : String, value : YAML::Any) : String?
      return nil unless value.as_a? || value.as_h?
      spec_type = ArgspecValidator.option_type(module_name, option) || return nil
      if SCALAR_CONVERTING_OPTION_TYPES.includes?(spec_type)
        return RoleBoolKeywords.python_repr(value)
      end
      # A list under a rejecting type is the shape the generic comma-join
      # destroys; a dict already reaches the checkers as its JSON text.
      return nil unless value.as_a?
      return nil unless SCALAR_REJECTING_OPTION_TYPES.includes?(spec_type)
      Krikri::NON_STRING_PARAM_PREFIX + value.to_json
    end

    # Whether a scalar string parses as a JSON object/array - the shape
    # Ansible's argument-spec machinery sees as text for str/list options
    # unless the parser marks it (see the deploy_helper/dnf_config_manager
    # branch above).
    private def self.json_container_string?(text : String) : Bool
      stripped = text.lstrip
      return false unless stripped.starts_with?('{') || stripped.starts_with?('[')
      parsed = JSON.parse(text) rescue return false
      parsed.raw.is_a?(Hash) || parsed.raw.is_a?(Array)
    end

    # The wire key for one module param (see the VARNAME_KEY_TYPE_PREFIX
    # comment in param_sentinels.cr, issue #2673): set_fact's arg keys are
    # fact names real validates with validate_variable_name, so a
    # non-string YAML key keeps its native type behind the marker;
    # set_stats' own arg keys (data/per_host/aggregate) are option names,
    # validated by its argspec instead, so they stay plain - the keys
    # set_stats validates are the sub-keys INSIDE `data:`, recorded by
    # #stats_data_key_types_json. Every other module's keys stay plain
    # stringified, exactly as before.
    private def self.param_wire_key(key : YAML::Any, module_short : String) : String
      text = key.to_s
      return text unless module_short == "set_fact"
      case raw = key.raw
      when String
        # A too-wide integer literal arrives as a bigint-sentinel STRING
        # (yaml_bigint.cr) - it IS an int to real, so it marks as one,
        # payload digits and all, rather than falling through unmarked
        # with the sentinel text as its wire key (issue #2673).
        if digits = Krikri.bigint_digits(raw)
          Krikri.varname_key_marked(digits, JSON::Any.new(digits.to_i64? || 0_i64))
        else
          text
        end
      when Time
        # A YAML date/datetime key: no JSON form, so the payload is its
        # ISO text as a JSON string and the type name ('date' vs
        # 'datetime') is re-derived from that text at the refusal site.
        Krikri.varname_key_marked(text, JSON::Any.new(Krikri.python_yaml_time_text(raw)))
      when Int64, Int32, Float64, Bool, Nil
        Krikri.varname_key_marked(text, JSON::Any.new(raw))
      else
        text
      end
    end

    # set_stats' `data:` sub-keys' native YAML values, as the JSON
    # payload behind Krikri::DATA_KEY_TYPES_SUFFIX on the `data` param
    # value (issue #2673): set_stats' action validates every `data` key
    # with validate_variable_name, but the sub-keys travel inside the
    # param's NATIVE_TYPED_PREFIX JSON payload, whose keys can only be
    # strings - so a non-string sub-key's type records here, keyed by its
    # wire text. A YAML Time sub-key records as {"$time": iso} (JSON has
    # no date type); a container sub-key records its JSON shape, which
    # validate_variable_name reports by type alone.
    private def self.stats_data_key_types_json(data : YAML::Any) : String
      payload = Hash(String, JSON::Any).new
      data.as_h.each do |key, _|
        case raw = key.raw
        when String then next
        when Time
          payload[key.to_s] = JSON.parse({"$time" => Krikri.python_yaml_time_text(raw)}.to_json)
        when Int64, Int32, Float64, Bool, Nil
          payload[key.to_s] = JSON::Any.new(raw)
        else
          begin
            payload[key.to_s] = Vault.yaml_value_to_json(key)
          rescue
            next
          end
        end
      end
      payload.to_json
    end

    # Per-(module, key) parameter wire strategies (issue #3417), keyed by
    # the normalized module short name and parameter key. A strategy returns
    # the wire text for a value shape it owns, or nil to fall through to the
    # next matching strategy / the generic value-shape wire below. Exact
    # (module, key) entries win over module-wide entries.
    private enum ParamWireStrategy
      AssertThat
      AssertMessage
      SetFact
      DebugMsg
      NonStringHashOrArray
      NonStringRawContainer
      NonStringArray
      SetStatsData
      MysqlDbName
      MarkedListJson
      MysqlQuery
      MysqlQueryBoundArgs
      SudoersCommands
      IniFileValues
      IniFileSectionHasValues
      DebconfValue
      DockerContainerList
      RawCommandArgv
      XmlChildren
      FindListOption
      FindMode
      DeployHelperAny
      JsonContainerStringAny
      PostgresqlQueryContainer
      AptListOrString
    end

    private PARAM_WIRE_DISPATCH = begin
      dispatch = Hash({String, String}, ParamWireStrategy).new
      {
        {"assert", "that"}                   => ParamWireStrategy::AssertThat,
        {"assert", "fail_msg"}               => ParamWireStrategy::AssertMessage,
        {"assert", "msg"}                    => ParamWireStrategy::AssertMessage,
        {"assert", "success_msg"}            => ParamWireStrategy::AssertMessage,
        {"debug", "msg"}                     => ParamWireStrategy::DebugMsg,
        {"fail", "msg"}                      => ParamWireStrategy::NonStringRawContainer,
        {"uri", "body"}                      => ParamWireStrategy::NonStringHashOrArray,
        {"copy", "content"}                  => ParamWireStrategy::NonStringHashOrArray,
        {"fetch", "src"}                     => ParamWireStrategy::NonStringHashOrArray,
        {"fetch", "dest"}                    => ParamWireStrategy::NonStringHashOrArray,
        {"set_stats", "data"}                => ParamWireStrategy::SetStatsData,
        {"mysql_db", "name"}                 => ParamWireStrategy::MysqlDbName,
        {"mysql_user", "priv"}               => ParamWireStrategy::NonStringHashOrArray,
        {"mysql_query", "query"}             => ParamWireStrategy::MysqlQuery,
        {"mysql_info", "filter"}             => ParamWireStrategy::MarkedListJson,
        {"mysql_info", "exclude_fields"}     => ParamWireStrategy::MarkedListJson,
        {"mysql_query", "positional_args"}   => ParamWireStrategy::MysqlQueryBoundArgs,
        {"mysql_query", "named_args"}        => ParamWireStrategy::MysqlQueryBoundArgs,
        {"mysql_query", "session_vars"}      => ParamWireStrategy::MysqlQueryBoundArgs,
        {"sudoers", "commands"}              => ParamWireStrategy::SudoersCommands,
        {"ini_file", "values"}               => ParamWireStrategy::IniFileValues,
        {"ini_file", "section_has_values"}   => ParamWireStrategy::IniFileSectionHasValues,
        {"debconf", "value"}                 => ParamWireStrategy::DebconfValue,
        {"debconf", "answer"}                => ParamWireStrategy::DebconfValue,
        {"dconf", "value"}                   => ParamWireStrategy::NonStringHashOrArray,
        {"xml", "set_children"}              => ParamWireStrategy::XmlChildren,
        {"xml", "add_children"}              => ParamWireStrategy::XmlChildren,
        {"find", "mode"}                     => ParamWireStrategy::FindMode,
        {"dnf_config_manager", "name"}       => ParamWireStrategy::NonStringHashOrArray,
        {"dnf_config_manager", "state"}      => ParamWireStrategy::NonStringHashOrArray,
        {"apt", "name"}                      => ParamWireStrategy::AptListOrString,
        {"apt", "package"}                   => ParamWireStrategy::AptListOrString,
        {"apt", "pkg"}                       => ParamWireStrategy::AptListOrString,
        {"yum_repository", "baseurl"}        => ParamWireStrategy::NonStringArray,
        {"yum_repository", "gpgkey"}         => ParamWireStrategy::NonStringArray,
        {"yum_repository", "exclude"}        => ParamWireStrategy::NonStringArray,
        {"yum_repository", "includepkgs"}    => ParamWireStrategy::NonStringArray,
        {"yum_repository", "password"}       => ParamWireStrategy::NonStringHashOrArray,
        {"yum_repository", "proxy_password"} => ParamWireStrategy::NonStringHashOrArray,
      }.each { |pair, strategy| dispatch[pair] = strategy }

      {"package", "zypper"}.each do |mod|
        {"name", "pkg"}.each { |key| dispatch[{mod, key}] = ParamWireStrategy::NonStringRawContainer }
      end
      {"dnf", "dnf5", "yum", "dnf_versionlock", "yum_versionlock"}.each do |mod|
        {"name", "pkg", "state"}.each { |key| dispatch[{mod, key}] = ParamWireStrategy::NonStringRawContainer }
      end
      {"name", "use"}.each { |key| dispatch[{"hostname", key}] = ParamWireStrategy::NonStringRawContainer }
      {"name", "hostname", "host"}.each { |key| dispatch[{"add_host", key}] = ParamWireStrategy::NonStringRawContainer }
      {"groupname", "groups", "group"}.each { |key| dispatch[{"add_host", key}] = ParamWireStrategy::NonStringArray }
      {"name", "remote", "method", "state", "executable", "no_dependencies"}.each do |key|
        dispatch[{"flatpak", key}] = ParamWireStrategy::NonStringRawContainer
      end
      {"paths", "name", "path", "patterns", "pattern", "excludes", "exclude"}.each do |key|
        dispatch[{"find", key}] = ParamWireStrategy::FindListOption
      end
      {"query", "positional_args", "named_args", "search_path"}.each do |key|
        dispatch[{"postgresql_query", key}] = ParamWireStrategy::PostgresqlQueryContainer
      end
      PODMAN_CONTAINER_LIST_PARAMS.each do |mod|
        PODMAN_CONTAINER_LIST_KEYS.each { |key| dispatch[{mod, key}] = ParamWireStrategy::NonStringArray }
      end
      DOCKER_CONTAINER_LIST_PARAMS.each do |mod|
        DOCKER_CONTAINER_LIST_KEYS.each { |key| dispatch[{mod, key}] = ParamWireStrategy::DockerContainerList }
      end
      RAW_COMMAND_MODULES.each do |mod|
        next if mod.includes?('.')
        dispatch[{mod, "argv"}] = ParamWireStrategy::RawCommandArgv
      end
      dispatch
    end

    private PARAM_WIRE_MODULE_DISPATCH = {
      "set_fact"           => ParamWireStrategy::SetFact,
      "deploy_helper"      => ParamWireStrategy::DeployHelperAny,
      "dnf_config_manager" => ParamWireStrategy::JsonContainerStringAny,
    }

    # Applies the table/strategy dispatch for one module parameter, returning
    # the wire text or nil when no module-specific strategy claims the value.
    private def self.module_param_wire(module_short : String, key_text : String, value : YAML::Any) : String?
      if strategy = PARAM_WIRE_DISPATCH[{module_short, key_text}]?
        wire = apply_param_wire_strategy(strategy, value)
        return wire if wire
      end
      if strategy = PARAM_WIRE_MODULE_DISPATCH[module_short]?
        wire = apply_param_wire_strategy(strategy, value)
        return wire if wire
      end
      nil
    end

    private def self.apply_param_wire_strategy(strategy : ParamWireStrategy, value : YAML::Any) : String?
      case strategy
      when ParamWireStrategy::AssertThat
        # `that:` is a list of independent condition strings (or, per
        # Ansible, a single bare string) - stringify_value's own Array
        # handling joins with a comma, which would corrupt any condition
        # that itself contains one (e.g. a list literal like `x in [1, 2,
        # 3]`), so this is JSON-encoded instead and decoded back into an
        # Array(String) on the plugin side. A non-string item keeps its
        # YAML type under the member marker (live-verified vs 2.21.6:
        # `that: [123]`, `[null]` and `[{a: 1}]` fail "Conditional
        # expressions must be strings."/the empty-conditional wording,
        # while a bare bool item is a real bool whose false form reports
        # assertion: false); a plain string item stays bare text, so a
        # quoted "123"/"false" keeps the string shape real keeps.
        conditions = value.as_a?.try(&.map { |item| marked_list_member(item) }) ||
                     [value.raw.is_a?(String) ? stringify_value(value) : Krikri::NON_STRING_MEMBER_PREFIX + value.to_json]
        conditions.to_json
      when ParamWireStrategy::AssertMessage
        # assert's fail_msg/msg/success_msg (spec type str_or_list_of_str)
        # keep a LIST native the same way debug's msg container does:
        # Ansible's assert action assigns `result['msg'] = fail_msg`
        # verbatim, so a list-valued one fails with {"msg": ["a", "b"]}
        # and the [ERROR] chain reprs it "['a', 'b']" (live-verified vs
        # 2.21.6 on linux-system-roles.mssql's own EULA assert, issue
        # #1184 - the generic comma-join fused the lines into one string).
        # NATIVE_TYPED_PREFIX rather than bare JSON text so a literal
        # STRING that merely looks like a list ('["a"]') stays the string
        # Ansible keeps. Templated WHOLE values are never marked here - the
        # executor's whole-span structural evaluation owns their type.
        if value.as_a? || value.as_h? || value.raw.nil?
          Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(Vault.yaml_value_to_json(value))
        end
      when ParamWireStrategy::SetFact
        # Literal list/dict set_fact values JSON-encode so SetFactPlugin#coerce keeps
        # them containers/scalars by type (a comma-join fuses a list into a string).
        # Nested keys keep Python types (issue #2801); typed_keys avoids to_json crashes.
        if value.as_a? || value.as_h?
          Vault.yaml_value_to_json(value, typed_keys: true).to_json
        elsif fact_literal_scalar?(value)
          # Literal scalar set_fact values keep their YAML type via NATIVE_TYPED_PREFIX
          # JSON ("5" str vs 5 int vs 0644 octal 420 vs yes bool; live-verified vs
          # 2.19.11) - stringify+coerce re-inferred wrong types. Templated values excluded.
          fact_literal_wire_value(value)
        end
      when ParamWireStrategy::DebugMsg
        # debug: msg: 1 / true / 1.5 prints the native YAML scalar (real
        # templates msg through the native-typing Templar); the
        # strings-only wire would otherwise turn it into "1"/"true".
        if value.raw.is_a?(Int64) || value.raw.is_a?(Int32) || value.raw.is_a?(Float64) || value.raw.is_a?(Bool)
          fact_literal_wire_value(value)
        elsif value.raw.is_a?(Hash) || value.raw.is_a?(Array)
          # debug: msg: <list-or-dict> keeps the container native the same
          # way the scalar branch does: Ansible's debug action puts the
          # task arg into result['msg'] verbatim, so a YAML list msg
          # prints/registers as a real list (issue #7 - the generic
          # comma-join fused the items into one string). The
          # NATIVE_TYPED_PREFIX payload carries the leaves' `{{ }}`
          # templates intact; substitute_task_params renders them per-leaf
          # before the action plugin decodes the container. Templated
          # WHOLE values are never marked here.
          Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(Vault.yaml_value_to_json(value))
        end
      when ParamWireStrategy::NonStringHashOrArray
        # A YAML mapping/list under a container-aware option rides
        # NON_STRING_PARAM_PREFIX so the plugin can still tell it from a
        # user-authored string after demotion (issues #1489, #1959,
        # #2537, #2538, #2575, #2630, #2653).
        if value.as_h? || value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        end
      when ParamWireStrategy::NonStringRawContainer
        # Same NON_STRING_PARAM_PREFIX seam for the branches whose guard
        # tested raw Hash/Array (fail, package/zypper, dnf family,
        # hostname, add_host name, flatpak).
        if value.raw.is_a?(Hash) || value.raw.is_a?(Array)
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        end
      when ParamWireStrategy::NonStringArray
        # Same marker for options whose native shape matters only for a
        # YAML list (add_host groups, podman_container list options,
        # sudoers commands, yum_repository list options).
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        end
      when ParamWireStrategy::SetStatsData
        # set_stats is a controller-side ACTION plugin, and its `data` is
        # templated natively before the dict-shape check: a YAML mapping
        # succeeds while a STRING that merely looks like JSON fails with
        # "The 'data' option needs to be a dictionary/hash" (issue #1242).
        # The mapping rides NATIVE_TYPED_PREFIX, with non-string sub-key
        # types recorded in the suffix (issue #2673); the recursive
        # converter avoids to_json crashing on a bool/null sub-key.
        if value.as_h?
          Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(Vault.yaml_value_to_json(value)) + Krikri::DATA_KEY_TYPES_SUFFIX + stats_data_key_types_json(value)
        end
      when ParamWireStrategy::MysqlDbName
        # `name:` is `type='list', elements='str'` in Ansible's mysql_db
        # (a multi-database run is a single task), so the generic
        # comma-join would fuse the names into one string. JSON-encoded
        # here; MysqlDbPlugin#parse_name_list decodes it back.
        if list = value.as_a?
          list.map { |item| stringify_value(item) }.to_json
        end
      when ParamWireStrategy::MarkedListJson
        # mysql_query's list `query:` and mysql_info's filter lists:
        # JSON-encoded with non-string members keeping their YAML type
        # under the member marker so the plugin applies its own
        # elements='str' check.
        if list = value.as_a?
          list.map { |item| marked_list_member(item) }.to_json
        end
      when ParamWireStrategy::MysqlQuery
        # `query:` as a list of independent SQL statements avoids
        # comma-joining hazard; a mapping is rejected by mysql_query.py's
        # own type check, so it rides the whole-value marker instead.
        if list = value.as_a?
          list.map { |item| marked_list_member(item) }.to_json
        elsif value.as_h?
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        end
      when ParamWireStrategy::MysqlQueryBoundArgs
        # `positional_args:` (list), `named_args:`/`session_vars:` (dict)
        # are pymysql's client-side bound parameters - the same JSON wire
        # as `query:` above, with members keeping native YAML types.
        if list = value.as_a?
          list.map { |item| marked_list_member(item) }.to_json
        elsif value.as_h?
          value.as_h.each_with_object(Hash(String, String).new) do |pair, encoded|
            encoded[pair[0].to_s] = marked_list_member(pair[1])
          end.to_json
        end
      when ParamWireStrategy::SudoersCommands
        # `commands:` is type=list, elements=str - keep the native list
        # JSON so the plugin can split only scalar strings; a scalar
        # string (even JSON-looking) stays a marked string instead of
        # being parsed as JSON.
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        elsif (text = value.as_s?) && !text.includes?("{{") && !text.includes?("{%") && !text.includes?("{#")
          Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(text).to_json
        end
      when ParamWireStrategy::IniFileValues
        # `values:` list has the same comma-joining hazard (and an empty
        # string element would vanish into a leading comma), so it is
        # marked JSON; a scalar string is split on commas by Ansible's
        # type=list and must stay a marked string.
        if list = value.as_a?
          entries = list.map { |item| stringify_value(item) }
          Krikri::NON_STRING_PARAM_PREFIX + entries.to_json
        elsif (text = value.as_s?) && !text.includes?("{{") && !text.includes?("{%") && !text.includes?("{#")
          Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(text).to_json
        end
      when ParamWireStrategy::IniFileSectionHasValues
        # A list of string section conditions is a list of dicts to
        # Ansible's argspec (check_type_dict converts each member); the
        # generic comma-join would pass one bare string and reject it
        # before the module runs. JSON-encode only the nonempty all-string
        # list shape.
        if (list = value.as_a?) && !list.empty? && list.all? { |item| item.raw.is_a?(String) }
          list.map { |item| item.as_s }.to_json
        end
      when ParamWireStrategy::DebconfValue
        # debconf's `value:` is type raw and, after 2.17, a list under
        # `vtype: multiselect` reaches the module natively (sorted and
        # joined with ", "). JSON-encoded here; DebconfPlugin's
        # #value_array_param decodes it back.
        value.to_json if value.as_a?
      when ParamWireStrategy::DockerContainerList
        # community.docker's docker_container list-typed options (and the
        # list form of its dict-typed env/labels) travel JSON-encoded so
        # commas inside elements stay inside their element; nested members
        # keep their native JSON shape (issue #2529).
        if list = value.as_a?
          docker_container_list_wire(list)
        end
      when ParamWireStrategy::RawCommandArgv
        # `argv:` (command:'s list form) avoids shell quoting; JSON-encoded
        # so commas/spaces inside an argument stay one element.
        if list = value.as_a?
          list.map { |item| stringify_value(item) }.to_json
        end
      when ParamWireStrategy::XmlChildren
        # community.general.xml's set_children/add_children are
        # type=list, elements=raw: Ansible's check_type_list hands the
        # module a REAL list whose members keep their YAML types. The
        # native container rides the whole-value literal marker and
        # XmlPlugin#children_param decodes it back.
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + Vault.yaml_value_to_json(value).to_json
        end
      when ParamWireStrategy::FindListOption
        # find's list options keep their native shape (a comma inside a
        # list member is one member; a quoted string that looks like a
        # bracketed list is still that literal string).
        if value.as_a? || value.as_h? || value.raw.is_a?(Int64 | Int32 | Float64 | Bool) ||
           ((str = value.as_s?) && str.strip.starts_with?('[') && str.strip.ends_with?(']'))
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        end
      when ParamWireStrategy::FindMode
        # find.py's mode guard rejects a truthy non-string (including an
        # unquoted YAML octal-looking int like 0644) and treats a falsy
        # non-string (0/false) as no mode; the permission modules'
        # int-to-octal rescue below must not turn that int into a string.
        if !value.raw.nil? && !value.as_s?
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        end
      when ParamWireStrategy::DeployHelperAny
        # deploy_helper's keep_releases: is type:int; a literal empty list
        # is a list to check_type_int, so keep the empty container marked.
        if value.as_a?.try(&.empty?)
          Krikri::NON_STRING_PARAM_PREFIX + "[]"
        elsif (text = value.as_s?) && json_container_string?(text)
          # A quoted string that merely looks like a JSON object/array is
          # a Python str to check_type_str/list, not a container.
          Krikri::NON_STRING_PARAM_PREFIX + text.to_json
        end
      when ParamWireStrategy::JsonContainerStringAny
        # Same quoted-JSON-string guard for dnf_config_manager's options
        # whose argspec type is list/str rather than raw.
        if (text = value.as_s?) && json_container_string?(text)
          Krikri::NON_STRING_PARAM_PREFIX + text.to_json
        end
      when ParamWireStrategy::PostgresqlQueryContainer
        # postgresql_query's query/positional_args/named_args/search_path
        # are raw/list/dict options whose elements can contain SQL commas,
        # template text or native non-string members; keep the container
        # JSON behind the non-string marker (same wire as mysql_query).
        if value.as_a? || value.as_h?
          Krikri::NON_STRING_PARAM_PREFIX + Vault.yaml_value_to_json(value).to_json
        end
      when ParamWireStrategy::AptListOrString
        # apt's `name:` is type=list, elements=str: a YAML list stays a
        # native container, while a quoted string is a Python str that
        # check_type_list comma-splits - even one that looks like JSON
        # ("[]" is one package name, not an empty list).
        if value.as_a?
          Krikri::NON_STRING_PARAM_PREFIX + value.to_json
        elsif (text = value.as_s?) && !text.includes?("{{") && !text.includes?("{%") && !text.includes?("{#")
          Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(text).to_json
        end
      end
    end

    # The value-shape fallback wire for parameters with no module-specific
    # strategy: generic empty lists, scalar-option containers, container vs
    # scalar lists, the YAML-octal mode rescue, null/scalar/native containers
    # and the plain stringified default.
    private def self.generic_param_wire(module_name : String, key_text : String, value : YAML::Any) : String
      if value.as_a?.try(&.empty?)
        # A literal empty-list param value (any module, any key - Ansible
        # keeps a literal YAML `[]` a natively-typed empty container) must
        # stay distinguishable from an empty STRING on the strings-only
        # plugin wire. "[]" is the same wire text the templated whole-span
        # path already renders an empty container to.
        "[]"
      elsif (scalar_container_wire = scalar_option_container_wire(module_name, key_text, value))
        # A non-string YAML container given to an option whose argspec
        # type is scalar: str/path keep Python str() text, rejecting
        # types carry it natively under NON_STRING_PARAM_PREFIX.
        scalar_container_wire
      elsif (list = value.as_a?) && list.any? { |item| item.raw.is_a?(Hash) || item.raw.is_a?(Array) }
        # A literal list carrying dict or nested-list members keeps every
        # member natively typed under the whole-value marker (group_by,
        # add_host groups); the executor templates its leaves one by one.
        Krikri::NON_STRING_PARAM_PREFIX + value.to_json
      elsif (list = value.as_a?)
        # A literal non-empty YAML list without dict members - the generic
        # comma-joined wire form every list param already travels as.
        # Non-string scalar members keep their YAML type under the member
        # marker; every demotion site reduces them back to the member text
        # stringify_value always produced.
        list.map { |item| marked_list_member(item) }.join(",")
      elsif key_text.in?({"mode", "directory_mode"}) && (raw = value.raw).is_a?(Int64 | Int32) && mode_octal_rescue_applies?(module_name, key_text)
        # `mode: 0770` (unquoted) is ambiguous YAML: Crystal resolves it to
        # decimal 504, and file.cr's octal parser would corrupt it a second
        # time. Re-derive the original octal digit text and prepend "0" for
        # template.cr/copy.cr's octal-vs-decimal branch. Only permission-
        # style modules whose mode is type raw take this rescue.
        "0" + raw.to_s(8)
      elsif value.raw.nil?
        # A literal YAML null param value is Python None in ansible-core -
        # NOT an empty string. Ride NONE_SENTINEL like whole-span null.
        NONE_SENTINEL
      elsif value.raw.is_a?(Int64 | Int32 | Float64 | Bool)
        # A non-string scalar literal keeps its YAML type across the
        # strings-only wire under NON_STRING_PARAM_PREFIX; BasePlugin
        # demotes it back to stringify_value's exact string while retaining
        # the native value for type-checking plugins.
        Krikri::NON_STRING_PARAM_PREFIX + value.to_json
      elsif value.as_h?
        # A literal mapping arg with no special wire of its own travels as
        # the whole-value marker carrying its leaf-typed JSON so the
        # executor can render leaves and re-encode (issue #2882).
        Krikri::NON_STRING_PARAM_PREFIX + Vault.maybe_decrypt(value.to_json)
      else
        Vault.maybe_decrypt(stringify_value(value))
      end
    end

    private def self.parse_module_params(yaml : YAML::Any, module_name : String) : Hash(String, String)
      params = Hash(String, String).new
      module_short = module_name.split('.').last

      # Handle different parameter formats
      if yaml.as_h?
        # Hash format: key-value pairs
        yaml.as_h.each do |key, value|
          # The wire key for this param (issue #2673): for the two
          # action plugins whose arg keys real validates as variable
          # names (set_fact's fact names, set_stats' `data:` sub-keys -
          # the latter ride the `data` param's native JSON payload, see
          # #stats_data_key_types_json), a non-string YAML key keeps its
          # native type behind VARNAME_KEY_TYPE_PREFIX so the plugin's
          # validate_variable_name refusal can name it ('1' of type
          # 'int', 'True' of type 'bool', ...). Every other module keeps
          # the plain stringified key it always had: real's arg
          # finalization sorts keys across types and crashes
          # nondeterministically there, a shape no validate call names.
          param_key = param_wire_key(key, module_short)
          params[param_key] =
            module_param_wire(module_short, key.to_s, value) ||
              generic_param_wire(module_name, key.to_s, value)
        end
      elsif yaml.as_s?
        # String params: raw command modules keep the line verbatim; other modules
        # parse Ansible free-form k=v instead of dumping everything to _raw_params.
        if RAW_COMMAND_MODULES.includes?(module_short)
          # command:/shell: specials are extracted at any position (see
          # extract_command_special_params) after the line-continuation strip, so
          # `iptables -F creates=/x` does not run creates= literally.
          cmd, special = extract_command_special_params(strip_line_continuation_tokens(yaml.as_s))
          params["cmd"] = cmd
          special.each { |key, value| params[key] = value }
        else
          # A whole-`{{ }}` string arg is Ansible's whole-template shape: stash under
          # _templated_args for run-time resolution. Tested as written (unstripped),
          # as Ansible's is_possibly_all_template does.
          if possibly_all_template?(yaml.as_s) && !RAW_COMMAND_MODULES.includes?(module_short)
            params["_templated_args"] = yaml.as_s.strip
            # Ansible only warns when its parse_kv split of the UNRENDERED
            # string leaves free-form text: `set_fact: "{{ k }}={{ 'a b' }}"`
            # is one key=value token and silent, while `debug: "{{ d }}"`
            # leaves "{{ d }}" and warns. Decided here, not in the executor,
            # because by then the value has been rendered and its spaces
            # can split a key=value token into a bare word.
            params["_argsplat_warn"] = "1" if parse_inline_kv_params(yaml.as_s)[1]
          else
            # Starts+ends with any Jinja delimiters also warns as a whole-template
            # (live-verified vs 2.19.11) but deliberately does not widen _templated_args;
            # this marker only drives the executor's argsplat warning.
            if starts_and_ends_with_jinja_delimiters?(yaml.as_s)
              params["_argsplat_block_marker"] = "1"
            end
            # A free-form args token beginning unquoted {% is a whole-template shape in
            # split_args and finalizes as dict-or-error (issue #149): flagged here, the
            # executor re-renders and fails through Ansible's finalizer. Quoted/both-ends
            # delimiters stay on their existing paths.
            if !starts_and_ends_with_jinja_delimiters?(yaml.as_s) &&
               split_shell_like(strip_line_continuation_tokens(yaml.as_s)).any? { |token, _| token.starts_with?("{%") }
              # The raw text rides along (every plugin's validation ignores
              # `_`-prefixed keys) so the executor can render the whole
              # string the way Ansible's finalizer does.
              params["_jinja_block_args"] = yaml.as_s.strip
            end
            # Ansible's parse_kv only puts "_raw_params" in the result when
            # the string actually contained tokens with no "=" (leftover
            # free-form text); a fully key=value string produces NO
            # "_raw_params" at all (round-found: apt rejected it as
            # "Unsupported parameters ...: _raw_params").
            kv_params, raw_leftover = parse_inline_kv_params(yaml.as_s)
            # Free-form `set_fact: a=5` k=v values: a literal value is a
            # plain STRING in ansible-core (live-verified vs 2.19.11), so it
            # gets the same NATIVE_TYPED_PREFIX str-preservation as the dict
            # form above; templated values stay raw for the executor.
            if module_short == "set_fact"
              kv_params.each do |key, value|
                params[key] = value.includes?("{{") || value.includes?("{%") || value.includes?("{#") ? value : Krikri::NATIVE_TYPED_PREFIX + value.to_json
              end
            elsif module_short == "assert"
              kv_params.each do |key, value|
                # Ansible's parse_kv leaves a free-form `that=...` value a
                # single string, and assert treats a non-list `that` as one
                # condition (`that = [that]`; live-verified vs 2.21.6). The
                # plugin decodes the hash-form array wire, so JSON-wrap it.
                params[key] = key == "that" ? [value].to_json : value
              end
            else
              kv_params.each { |key, value| params[key] = value }
            end
            params["_raw_params"] = raw_leftover if raw_leftover
          end
        end
      else
        # Other types. A null args value (`ansible.builtin.package_facts:` with
        # nothing after the colon) is NO params in Ansible - a phantom
        # "value" key would read as an unsupported option to the argspec
        # validator (Ansible accepts the bare module call).
        params["value"] = stringify_value(yaml) unless yaml.raw.nil?
      end

      params
    end

    # LiteralParam entries for args whose type the flat wire loses: containers
    # (native JSON, or container-flag if templated), flat scalar lists (member
    # texts), non-string scalars, marker/JSON-looking strings. Plain strings
    # need no entry - the wire carries them verbatim (staleness guard: wire).
    def self.literal_param_values(yaml : YAML::Any, params : Hash(String, String)) : Hash(String, LiteralParam)?
      hash = yaml.as_h?
      return nil unless hash
      typed = nil
      hash.each do |key, value|
        name = key.to_s
        wire = params[name]?
        next unless wire
        literal = literal_param(value, wire)
        next unless literal
        (typed ||= Hash(String, LiteralParam).new)[name] = literal
      end
      typed
    end

    private def self.literal_param(value : YAML::Any, wire : String) : LiteralParam?
      case raw = value.raw
      when Array
        # A list with dict/nested-list members travels as JSON text (the
        # parse-time branch above), so the wire keeps every member's type;
        # only an all-scalar list is comma-joined and needs a member record.
        if raw.any? { |item| item.raw.is_a?(Hash) || item.raw.is_a?(Array) }
          return LiteralParam.new(wire, container: true) if templated_value?(value)
          return LiteralParam.new(wire, value: native_param_json(value))
        end
        if templated_value?(value)
          return LiteralParam.new(wire, members: raw.map { |item| marked_list_member(item) })
        end
        LiteralParam.new(wire, value: native_param_json(value))
      when Hash
        if templated_value?(value)
          LiteralParam.new(wire, container: true)
        else
          LiteralParam.new(wire, value: native_param_json(value))
        end
      when String
        return nil if templated_text?(raw)
        if raw.starts_with?("\u{E000}") || raw == NONE_SENTINEL
          LiteralParam.new(wire, value: JSON::Any.new(raw))
        else
          stripped = raw.lstrip
          json_looking = stripped.starts_with?('{') || stripped.starts_with?('[')
          json_looking ? LiteralParam.new(wire, value: JSON::Any.new(raw)) : nil
        end
      else
        # Every other scalar (bool/int/float/null, and a YAML timestamp,
        # which travels as text either way) keeps its own type.
        LiteralParam.new(wire, value: native_param_json(value))
      end
    end

    # The typed `args` copy is an extra, never a parse-time requirement: a
    # YAML shape Crystal's own conversion cannot put into JSON::Any (it is
    # already a string on the params wire) simply goes untyped.
    private def self.native_param_json(value : YAML::Any) : JSON::Any
      Vault.yaml_value_to_json(value)
    rescue
      JSON::Any.new(value.to_s)
    end

    # Whether *value* holds a template delimiter anywhere - a leaf string
    # (or, for a mapping, a key). Such a container's type is only known
    # after rendering.
    private def self.templated_value?(value : YAML::Any) : Bool
      case raw = value.raw
      when String then templated_text?(raw)
      when Array  then raw.any? { |item| templated_value?(item) }
      when Hash   then raw.any? { |key, item| templated_text?(key.to_s) || templated_value?(item) }
      else             false
      end
    end

    private def self.templated_text?(text : String) : Bool
      text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
    end

    # Parses Ansible's free-form inline `key=value key2="quoted
    # value" key3='{{ a_template }}'` task-arg syntax into individual
    # Public entry point for the executor's runtime re-parse of a
    # templated action:/local_action: free-form string (see
    # Task#templated_action / TaskExecutor#resolve_templated_action):
    # the module name is only known after substitution, so the rest of
    # the string can't be shaped into params at parse time.
    def self.parse_free_form_params(s : String, module_name : String) : Hash(String, String)
      parse_module_params(YAML::Any.new(s), module_name)
    end

    # Ansible's is_possibly_all_template, narrowed to the variable
    # delimiters: true when the string STARTS with `{{` and ENDS with
    # `}}` (a folded `>` scalar keeps its trailing newline and so is not
    # one). Ansible also accepts the `{% %}`/`{# #}` pairs, but krikri's
    # `_templated_args` sentinel only ever drove `{{ }}` whole-args
    # resolution, so widening it here would change how those values
    # resolve, not just whether a warning prints. Whether the sentinel
    # warns is decided by the `_argsplat_warn` marker beside it (ansible
    # only warns when its parse_kv split leaves free-form text).
    private def self.possibly_all_template?(s : String) : Bool
      s.starts_with?("{{") && s.ends_with?("}}")
    end

    # Ansible's TemplateOverrides._starts_and_ends_with_jinja_delimiters
    # Observed behavior: true when the string
    # starts with ANY of the variable/block/comment start markers AND ends
    # with ANY of the three end markers - the two lists are checked
    # independently, so a mixed pair (`{{ x %}`) counts too. Used for the
    # `{% ... %}`/`{# ... #}` string-args marker above; the `{{ }}`-only
    # possibly_all_template? stays the sentinel's own (resolution-driving)
    # condition.
    private def self.starts_and_ends_with_jinja_delimiters?(s : String) : Bool
      {"{{", "{%", "{#"}.any? { |marker| s.starts_with?(marker) } &&
        {"}}", "%}", "#}"}.any? { |marker| s.ends_with?(marker) }
    end

    # Returns the key=value params plus, as a second tuple element, the
    # leftover free-form text (tokens with no "=" - Ansible's
    # parse_kv raw_params list, joined back with single spaces) or nil
    # when every token was a key=value pair.
    def self.parse_inline_kv_params_public(s : String) : {Hash(String, String), String?}
      parse_inline_kv_params(s)
    end

    private def self.parse_inline_kv_params(s : String) : {Hash(String, String), String?}
      params = Hash(String, String).new
      raw_tokens = [] of String
      # Ansible's parse_kv runs split_args on EVERY module's
      # free-form string, not just command:/shell: - the standalone-`\`
      # line-continuation drop (see strip_line_continuation_tokens) is
      # part of that shared tokenization, so non-command modules get the
      # same treatment on their k=v / _raw_params split.
      split_shell_like(strip_line_continuation_tokens(s)).each do |token, _end_offset|
        # Ansible's parse_kv runs _decode_escapes over EVERY token (key and
        # value alike) BEFORE the '=' split - observed vs 2.19.11:
        # free-form `debug: msg="{{ s.split('\n') }}"` reaches the template
        # with a REAL newline inside the '\n' (so split works), while the
        # YAML dict form is decoded by YAML and the JinjaRenderer's
        # verbatim expression strings are untouched. The leftover
        # raw-params text keeps the ORIGINAL undecoded tokens, matching
        # parse_kv's raw_params.append(orig_x) - that is what keeps
        # command:/shell: free-form text un-decoded.
        decoded = decode_kv_escapes(token)
        eq = find_unescaped_kv_separator(decoded)
        if eq.nil?
          # parse_kv only rewrites `\=` to `=` when a token had no
          # unescaped separator at all (its escaped-equals fallback);
          # a plain no-'=' token keeps its original text.
          raw_tokens << (decoded.includes?("\\=") ? decoded.gsub("\\=", "=") : token)
        else
          dchars = decoded.chars
          params[dchars[0, eq].join.strip] = unquote_inline_value(dchars[(eq + 1)..].join.strip)
        end
      end
      {params, raw_tokens.empty? ? nil : raw_tokens.join(" ")}
    end

    # Mirrors ansible.parsing.splitter._decode_escapes: decodes the
    # single-character escapes (\\ \' \" \a \b \f \n \r \t \v) and the
    # fixed-width hex escapes (\xHH, \uHHHH, \UHHHHHHHH) exactly like
    # Python's codecs unicode-escape does; an escape with too few hex
    # digits or an unrecognized escaped character (including `\=`) is
    # left verbatim, same as the upstream regex that simply fails to
    # match it. Unknown escapes must stay untouched so `path=C:\Users`
    # survives and `\=` keeps blocking the key/value split.
    private def self.decode_kv_escapes(s : String) : String
      return s unless s.includes?("\\")
      chars = s.chars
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
          case n
          when 'a'
            b << "\a"
            i += 2
          when 'b'
            b << "\b"
            i += 2
          when 'f'
            b << "\f"
            i += 2
          when 'n'
            b << "\n"
            i += 2
          when 'r'
            b << "\r"
            i += 2
          when 't'
            b << "\t"
            i += 2
          when 'v'
            b << "\v"
            i += 2
          when '\\', '\'', '"'
            b << n
            i += 2
          when 'x', 'u', 'U'
            width = n == 'x' ? 2 : (n == 'u' ? 4 : 8)
            if i + 2 + width <= size && (cp = chars[i + 2, width].join.to_i?(16)) && cp <= 0x10FFFF && !(0xD800 <= cp <= 0xDFFF)
              b << cp.chr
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

    # parse_kv scans for the key/value '=' starting at index 1 (a leading
    # '=' is never a separator) and skips any '=' preceded by a backslash
    # - the escaped-equals form Ansible reserves for literal '=' values.
    private def self.find_unescaped_kv_separator(decoded : String) : Int32?
      chars = decoded.chars
      i = 1
      while i < chars.size
        return i if chars[i] == '=' && chars[i - 1] != '\\'
        i += 1
      end
      nil
    end

    # Tokenizes on whitespace outside quotes (values may contain spaces or
    # {{ }}), splits each token on its first `=`, strips one quote layer.
    # Tokens without `=` are skipped (callers fall back to `_raw_params`).
    # Returns token + END offset so callers can slice the original string.
    private def self.split_shell_like(s : String) : Array({String, Int32})
      tokens = [] of {String, Int32}
      current = String::Builder.new
      quote : Char? = nil
      brace_depth = 0
      chars = s.chars
      i = 0

      while i < chars.size
        char = chars[i]
        next_char = i + 1 < chars.size ? chars[i + 1] : nil

        if q = quote
          current << char
          quote = nil if char == q
        elsif brace_depth > 0
          if (char == '{' && (next_char == '{' || next_char == '%')) ||
             (char == '}' && next_char == '}') || (char == '%' && next_char == '}')
            current << char << (next_char || raise "BUG: next_char missing")
            brace_depth += 1 if char == '{'
            brace_depth -= 1 if char == '}' || char == '%'
            i += 1
          else
            current << char
          end
        elsif char == '{' && (next_char == '{' || next_char == '%')
          current << char << (next_char || raise "BUG: next_char missing")
          brace_depth += 1
          i += 1
        elsif char == '\'' || char == '"'
          quote = char
          current << char
        elsif char.whitespace?
          if current.bytesize > 0
            tokens << {current.to_s, i}
            current = String::Builder.new
          end
        else
          current << char
        end
        i += 1
      end
      tokens << {current.to_s, chars.size} if current.bytesize > 0
      tokens
    end

    private def self.unquote_inline_value(s : String) : String
      if (s.starts_with?('"') && s.ends_with?('"') && s.size >= 2) ||
         (s.starts_with?('\'') && s.ends_with?('\'') && s.size >= 2)
        s[1..-2]
      else
        s
      end
    end

    # Each COMPLETE top-level {% %} construct (opening through matching end*),
    # paired only: self-contained tags cannot contribute output, nested ones are
    # consumed by the outer render (the executor's _jinja_block_args needs
    # whole-construct renders; a lone {% if %} is a syntax error).
    OPENING_BLOCK_TAGS = {"if", "for", "block", "filter", "macro", "call", "with", "raw"}

    def self.jinja_block_constructs(s : String) : Array(String)
      constructs = [] of String
      stack = [] of String
      start = 0
      i = 0
      while (open = s.index("{%", i)) && (close = s.index("%}", open + 2))
        tag = s[(open + 2)...close].strip
        # `{%+`/`{%-` whitespace-control markers sit between the delimiter
        # and the tag keyword.
        word = tag.split[0]?.to_s.lchop('+').lchop('-')
        if OPENING_BLOCK_TAGS.includes?(word)
          stack << word
          start = open if stack.size == 1
        elsif word.starts_with?("end") && !stack.empty?
          stack.pop
          if stack.empty?
            constructs << s[start...(close + 2)]
          end
        end
        i = close + 2
      end
      constructs
    end

    # parse_kv's own whitelist: a free-form command:/shell: token whose
    # key is one of these becomes a module option instead of command
    # text (ansible.parsing.splitter.parse_kv with check_raw=True - the
    # exact set mod_args.py's parsing hands to the module).
    SPECIAL_COMMAND_PARAM_RE = /\A(creates|removes|chdir|executable|warn|stdin|stdin_add_newline|strip_empty_ends)=(.*)\z/m

    # The same whitelist spelled out for the legacy k=v merge deprecation:
    # parse_kv's check_raw=True branch tests the token's key text against
    # this list BEFORE stripping (see warn_legacy_kv_args_deprecation).
    PARSE_KV_COMMAND_SPECIALS = %w[creates removes chdir executable warn stdin stdin_add_newline strip_empty_ends]

    # Strips command:/shell: special `key=value` tokens (SPECIAL_COMMAND_PARAM_RE,
    # any position, as Ansible's parse_kv) off *raw*, returning (text, params).
    # Uses #split_shell_like so template-block boundaries cannot mis-tokenize.
    # Public: the executor re-runs this post-render on the rendered command.
    def self.extract_command_special_params(raw : String) : {String, Hash(String, String)}
      special = Hash(String, String).new
      tokens = split_shell_like(raw)

      # Classify every token: one of command:/shell:'s own recognized
      # special params (ANY position - Ansible's parse_kv examines each
      # whitespace-delimited token, leading, middle or trailing) or part
      # of the command itself. The full whitelist is parse_kv's own
      # (creates/removes/chdir/executable/warn/stdin/stdin_add_newline/
      # strip_empty_ends); `env VAR=1 somecommand` keeps VAR=1 because
      # VAR is not on it, exactly like real.
      kept_flags = tokens.map do |(token, _end_offset)|
        if (match = token.match(SPECIAL_COMMAND_PARAM_RE))
          # parse_kv's dict assignment - a duplicated key keeps its LAST
          # occurrence, not the first.
          special[match[1]] = unquote_inline_value(match[2])
          false
        else
          true
        end
      end

      return {raw, special} if kept_flags.all?
      return {"", special} if kept_flags.none?

      first_idx = -1
      last_idx = -1
      kept_flags.each_with_index do |kept, idx|
        next unless kept
        first_idx = idx if first_idx < 0
        last_idx = idx
      end
      return {raw, special} if first_idx < 0
      first_start = tokens[first_idx][1] - tokens[first_idx][0].size
      last_end = tokens[last_idx][1]

      # Whitespace between the last kept token and a TRAILING stripped
      # special: its newlines stay (split_args attached a line's "\n" to
      # the last param of that line, so `echo a\nchdir=/tmp` leaves
      # `_raw_params` "echo a\n"), its spaces do not (they collapsed
      # into the empty-token/join machinery around the stripped param).
      suffix = ""
      if last_idx + 1 < tokens.size
        gap_end = tokens[last_idx + 1][1] - tokens[last_idx + 1][0].size
        suffix = raw[last_end...gap_end].rstrip(' ')
      end

      # Copy the original bytes verbatim first-kept to last-kept token (leading
      # stripped specials vanish, internal newlines preserved - buluma.consul_ca),
      # minus each internal stripped special and its FOLLOWING whitespace run
      # (split_args+join_args's rule).
      result = String::Builder.new
      prev_end = first_start
      dropping_ws = false
      (first_idx..last_idx).each do |idx|
        token, end_offset = tokens[idx]
        start = end_offset - token.size
        unless dropping_ws
          result << raw[prev_end...start]
        end
        if kept_flags[idx]
          result << token
          dropping_ws = false
        else
          dropping_ws = true
        end
        prev_end = end_offset
      end
      result << suffix
      {result.to_s, special}
    end

    # Strips standalone line-continuation `\` tokens from free-form
    # command:/shell: strings, as Ansible's split_args does before templating:
    # drops lone-`\` tokens outside quotes (with {{ }}/{% %} depth tracking)
    # and suppresses the rejoined newline. Glued/quoted backslashes survive.
    # Parse-time raw text only; lossless when no standalone token exists.
    def self.strip_line_continuation_tokens(raw : String) : String
      return raw unless raw.includes?('\\')

      params = [] of String
      items = raw.split('\n')
      quote_char : Char? = nil
      inside_quotes = false
      print_depth = 0
      block_depth = 0
      comment_depth = 0

      items.each_with_index do |item, itemidx|
        tokens = item.split(' ')
        line_continuation = false

        tokens.each_with_index do |token, idx|
          if token.empty? && idx != 0
            # Consecutive spaces become empty tokens; real split_args
            # holds onto them so join_args can rebuild the original
            # spacing instead of collapsing runs to single spaces.
            params << "" if params.empty?
            params[-1] += " "
            next
          end

          if token == "\\" && !inside_quotes
            line_continuation = true
            next
          end

          was_inside_quotes = inside_quotes
          quote_char = toggle_quote_state(token, quote_char)
          inside_quotes = !quote_char.nil?
          appended = false

          if inside_quotes && !was_inside_quotes && print_depth == 0 && block_depth == 0 && comment_depth == 0
            params << token
            appended = true
          elsif print_depth != 0 || block_depth != 0 || comment_depth != 0 || inside_quotes || was_inside_quotes
            params << "" if params.empty?
            if idx == 0 && was_inside_quotes
              params[-1] = params[-1] + token
            else
              params[-1] = params[-1] + (idx > 0 ? " " : "") + token
            end
            appended = true
          end

          prev_print_depth = print_depth
          print_depth = count_jinja2_blocks(token, print_depth, "{{", "}}")
          if print_depth != prev_print_depth && !appended
            params << token
            appended = true
          end

          prev_block_depth = block_depth
          block_depth = count_jinja2_blocks(token, block_depth, "{%", "%}")
          if block_depth != prev_block_depth && !appended
            params << token
            appended = true
          end

          prev_comment_depth = comment_depth
          comment_depth = count_jinja2_blocks(token, comment_depth, "{#", "#}")
          if comment_depth != prev_comment_depth && !appended
            params << token
            appended = true
          end

          if print_depth == 0 && block_depth == 0 && comment_depth == 0 && !inside_quotes && !appended && !token.empty?
            params << token
          end
        end

        if items.size > 1 && itemidx != items.size - 1 && !line_continuation
          params << "" if params.empty?
          params[-1] += "\n"
        end
      end

      # join_args: entries rejoin with single spaces, except after an
      # entry that itself ends with a restored newline (real newlines
      # between statements survive verbatim).
      result = ""
      params.each do |entry|
        if result.empty? || result.ends_with?('\n')
          result += entry
        else
          result += " " + entry
        end
      end
      result
    end

    private def self.toggle_quote_state(token : String, quote_char : Char?) : Char?
      prev_char : Char? = nil
      state = quote_char
      token.each_char_with_index do |cur_char, idx|
        prev_char = idx > 0 ? token[idx - 1] : nil
        if (cur_char == '"' || cur_char == '\'') && prev_char != '\\'
          if state
            state = nil if cur_char == state
          else
            state = cur_char
          end
        end
      end
      state
    end

    private def self.count_jinja2_blocks(token : String, cur_depth : Int32, open_token : String, close_token : String) : Int32
      depth = cur_depth
      num_open = count_non_overlapping(token, open_token)
      num_close = count_non_overlapping(token, close_token)
      if num_open != num_close
        depth += num_open - num_close
        depth = 0 if depth < 0
      end
      depth
    end

    private def self.count_non_overlapping(token : String, needle : String) : Int32
      count = 0
      idx = 0
      while (pos = token.index(needle, idx))
        count += 1
        idx = pos + needle.size
      end
      count
    end

    # when:/changed_when:/failed_when: may be a *list* (AND-ed by Ansible).
    # Each element is parenthesized before joining so compound elements bind
    # tightly. Public: RoleLoader needs it for roles: entry when:.
    def self.condition_to_string(yaml : YAML::Any) : String
      if list = yaml.as_a?
        clauses = list.map { |item| safe_yaml_to_string(item).strip }.reject(&.empty?)
        return "" if clauses.empty?
        return clauses[0] if clauses.size == 1

        return clauses.map { |clause| "(#{clause})" }.join(" and ")
      end

      safe_yaml_to_string(yaml)
    end

    # Ansible's conditional keywords (`when:`/`until:`/`changed_when:`/
    # `failed_when:`) treat an explicit YAML null - or a list holding no
    # clause at all - as "keyword not given" and keep the field's default,
    # while an empty STRING is a broken expression they refuse ("Empty
    # conditional expressions are not allowed"). krikri routed the null
    # through condition_to_string, whose empty result ConditionalEvaluator
    # then failed on with "'' is undefined": devops_cmp.ansible_nodejs
    # writes a bare `when:` (an editing leftover) on its "Download
    # Node.js" task, which ansible runs and krikri died on in check mode
    # (issue #1204).
    def self.optional_condition_to_string(yaml : YAML::Any) : String?
      return nil if yaml.raw.nil?
      return nil if (list = yaml.as_a?) && list.all? { |item| item.raw.nil? }

      condition_to_string(yaml)
    end

    # when:-list kept per-item for STRICT evaluation (see Task#when_condition_list);
    # nil unless multi-item. Empty-string clauses are KEPT (real rejects them;
    # issue #2171); explicit null is no clause at all (live-verified vs 2.21.6).
    def self.condition_to_list(yaml : YAML::Any) : Array(String)?
      items = condition_list_items(yaml)
      return nil unless items

      clauses = items.map(&.[1])
      return nil if clauses.size <= 1

      clauses
    end

    # Each non-null item of a `when:`-style LIST paired with its original
    # YAML index - the index a source-map Origin lookup needs
    # (`.../when/<index>`), including when null items were skipped. nil
    # when the value is not a list.
    def self.condition_list_items(yaml : YAML::Any) : Array({Int32, String})?
      return nil unless list = yaml.as_a?

      items = [] of {Int32, String}
      list.each_with_index do |item, idx|
        next if item.raw.nil?
        items << {idx, safe_yaml_to_string(item).strip}
      end
      items
    end

    # The clauses of a `when:` whose YAML value is not a conditional real
    # will accept at all - see Task#non_string_when_clauses. The texts are
    # produced by the same helpers as condition_to_string/condition_to_list,
    # so the evaluator can recognise the exact clause it was handed.
    def self.non_string_condition_clauses(yaml : YAML::Any) : Array(String)?
      values = yaml.as_a? || [yaml]
      offending = values.select { |item| !item.raw.nil? && !non_string_condition_value?(item) }
        .map { |item| safe_yaml_to_string(item).strip }
      offending.empty? ? nil : offending
    end

    # A string (a bare or templated expression) and a bare boolean are the
    # two shapes real evaluates as a conditional; an int, float, sequence,
    # mapping or timestamp is refused by TYPE before any compile.
    private def self.non_string_condition_value?(yaml : YAML::Any) : Bool
      raw = yaml.raw
      raw.is_a?(String) || raw.is_a?(Bool)
    end

    # Boolean-or-template keywords (`ignore_errors:`/`check_mode:`/`diff:`):
    # literals parse normally; templates fall back (false for ignore_errors,
    # nil = inherit CLI flag for check_mode/diff - see parse_optional_bool_*).
    # Keeps the raw template text for runtime rendering (template_expression).
    private def self.template_expression(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil unless (raw = yaml.raw).is_a?(String)
      return nil unless raw.includes?("{{") || raw.includes?("{%")
      raw
    end

    # Ansible 2.21.6 boolean() spelling sets (convert_bool.py:
    # BOOLEANS_TRUE/FALSE) - the single set every bool keyword parser here
    # shares, so `become: "on"`, `ignore_errors: "y"` and `diff: "1.0"`
    # mean what real reads them as.
    BOOL_TRUE_STRINGS  = %w[y yes on 1 true t 1.0]
    BOOL_FALSE_STRINGS = %w[n no off 0 false f 0.0]

    # boolean() over a literal YAML scalar: nil for a non-scalar or an
    # unconvertible value (callers keep their own invalid-value handling).
    private def self.ansible_bool_value(yaml : YAML::Any?) : Bool?
      return nil unless yaml
      case raw = yaml.raw
      when Bool  then raw
      when Int   then (raw == 1) ? true : ((raw == 0) ? false : nil)
      when Float then (raw == 1.0) ? true : ((raw == 0.0) ? false : nil)
      when String
        case raw.strip.downcase
        when .in?(BOOL_TRUE_STRINGS)  then true
        when .in?(BOOL_FALSE_STRINGS) then false
        end
      end
    end

    private def self.parse_optional_bool_or_template(yaml : YAML::Any?) : Bool?
      ansible_bool_value(yaml)
    end

    # The one-letter/numeric string forms of ansible's boolean() tables
    # (BOOLEANS_TRUE/BOOLEANS_FALSE), alongside the true/yes/on and
    # false/no/off spellings parse_optional_bool_or_template has always
    # accepted.
    private def self.valid_bool_string?(value : String) : Bool
      case value.strip.downcase
      when .in?(BOOL_TRUE_STRINGS), .in?(BOOL_FALSE_STRINGS)
        true
      else
        false
      end
    end

    # The raw text of a task-level diff:/check_mode: value that is a
    # literal (not a template) but not a boolean() boolean - the value the
    # executor turns into ansible's "could not be converted to 'bool'"
    # keyword failure (issue #735). nil for every valid or templated
    # value; non-scalar YAML (a mapping/list where a bool was expected)
    # stays with the old lenient parse rather than inventing a conversion
    # error ansible reports differently.
    private def self.invalid_bool_keyword_text(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if template_expression(yaml)
      case raw = yaml.raw
      when Bool
        nil
      when Int
        (raw == 1 || raw == 0) ? nil : raw.to_s
      when Float
        (raw == 1.0 || raw == 0.0) ? nil : raw.to_s
      when String
        valid_bool_string?(raw) ? nil : raw
      end
    end

    # ansible's boolean(strict=True) over a LITERAL YAML value: a bool
    # passes, the numeric spellings 1/0 (and 1.0/0.0) convert, and a
    # string is lowercased and stripped before matching the word tables.
    private def self.literal_bool_convertible?(yaml : YAML::Any) : Bool
      case raw = yaml.raw
      when Bool    then true
      when Int64   then raw == 0 || raw == 1
      when Float64 then raw == 0.0 || raw == 1.0
      when String  then valid_bool_string?(raw)
      else              false
      end
    end

    # The Python repr of a LITERAL bool keyword value boolean() refuses, or
    # nil for an absent/null value, a template (real resolves those against
    # live vars at execution time) or a convertible one (issue #2922). The
    # repr, not the raw text, is what Base._get_validated_value's
    # `{value!r}` prints: `ignore_errors: 2` stays bare, a bad string keeps
    # its quotes, and a container prints with Python's spacing.
    private def self.invalid_bool_keyword_repr(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if yaml.raw.nil?
      return nil if template_expression(yaml)
      return nil if literal_bool_convertible?(yaml)
      RoleBoolKeywords.python_repr(yaml)
    end

    # Base._get_validated_value's `int` conversion: an int passes as-is,
    # and anything else goes through decimal.Decimal, whose value must equal
    # its own truncation (`Decimal(2.0) == 2` converts, `Decimal(1.5)`
    # raises the "would be truncated" DecimalException). A string is parsed
    # the same way, so "5" and "5.0" convert while "5.5" and "abc" do not.
    private def self.literal_int_convertible?(yaml : YAML::Any) : Bool
      case raw = yaml.raw
      when Bool then true
      when Int64
        true
      when Float64
        raw.finite? && raw == raw.trunc
      when String
        text = raw.strip
        if text.to_i64?
          true
        elsif number = text.to_f64?
          number.finite? && number == number.trunc
        else
          false
        end
      else
        false
      end
    end

    # The Python repr of a LITERAL int keyword value real's conversion
    # refuses (issue #2922) - same repr rule as invalid_bool_keyword_repr.
    private def self.invalid_int_keyword_repr(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if yaml.raw.nil?
      return nil if template_expression(yaml)
      return nil if literal_int_convertible?(yaml)
      RoleBoolKeywords.python_repr(yaml)
    end

    # _post_validate_debugger refuses a non-empty STRING outside the choice
    # set; a non-string value (`debugger: 1`) passes its `isinstance(value,
    # str)` guard, and a template is rendered against live vars before the
    # check. The enumeration is a Python frozenset, whose iteration order
    # is randomized per real process (two consecutive real runs disagree),
    # so krikri renders one fixed order.
    DEBUGGER_CHOICES      = ["on_unreachable", "always", "never", "on_skipped", "on_failed"]
    DEBUGGER_CHOICES_TEXT = "on_unreachable, always, never, on_skipped, on_failed"

    VALUE_CHECKED_KEYWORDS = {
      "no_log", "check_mode", "diff", "run_once", "ignore_errors",
      "ignore_unreachable", "any_errors_fatal", "debugger",
    }

    private def self.layer_invalid_keywords(outer : Hash(String, InheritedKeyword), hash : Hash(YAML::Any, YAML::Any), & : String -> {String, Int32, Int32}?) : Hash(String, InheritedKeyword)
      layered = outer
      VALUE_CHECKED_KEYWORDS.each do |keyword|
        next unless written = hash[keyword]?
        value = case keyword
                when "debugger"
                  invalid_debugger_value(written)
                when "no_log", "ignore_errors", "ignore_unreachable"
                  invalid_bool_keyword_repr(written)
                else
                  invalid_bool_keyword_text(written)
                end
        layered = layered.dup if layered.same?(outer)
        layered[keyword] = InheritedKeyword.new(value, value ? yield(keyword) : nil)
      end
      layered
    end

    private def self.invalid_debugger_value(yaml : YAML::Any?) : String?
      return nil unless yaml
      return nil if template_expression(yaml)
      raw = yaml.raw
      return nil unless raw.is_a?(String)
      return nil if raw.empty? || DEBUGGER_CHOICES.includes?(raw)
      raw
    end

    # The `no_log:` *hash* writes, or nil when it writes none.
    def self.written_no_log_scope(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : NoLogScope?
      return nil unless written = hash["no_log"]?
      no_log_scope_for(written, keyword_value_origin_tuple(source_file, source_map, source_prefix, source_index, "no_log"))
    end

    # An unconvertible literal still masks (see the own-keyword parse).
    def self.no_log_scope_for(written : YAML::Any, origin : {String, Int32, Int32}?) : NoLogScope
      invalid = invalid_bool_keyword_repr(written)
      NoLogScope.new(invalid ? true : (parse_become_value(written) || false), template_expression(written),
        raw_python_truthy?(written), invalid, origin)
    end

    private def self.parse_ignore_errors(yaml : YAML::Any?) : Bool
      return false unless yaml
      if (value = ansible_bool_value(yaml))
        return value
      end
      if (str = yaml.raw).is_a?(String) && str.strip.starts_with?("{{")
        # A templated value (`ignore_errors: "{{ ci_github_ignore_error }}"`,
        # levonet.ci_github_rm_branch's own idiom) - same parse-time-boolean
        # constraint and same default-to-true heuristic as parse_become_value
        # just below: a real playbook essentially never writes
        # `ignore_errors: "{{ x }}"` to mean "no, don't ignore" (a literal
        # `ignore_errors: false` is how that's actually expressed), so
        # defaulting true here is right far more often than false - and,
        # critically, never worse than the previous behavior of always
        # hard-failing the task Ansible would have silently ignored.
        true
      else
        false
      end
    end

    # `become:` at parse time: literal booleans normally; a templated string
    # defaults to true (real playbooks do not write `become: "{{ x }}"` to mean
    # false) instead of raising/dropping the whole task. Full deferred
    # evaluation would need a runtime-resolved Task#become.
    private def self.parse_become_value(yaml : YAML::Any?) : Bool?
      return nil unless yaml
      return true if (raw = yaml.raw).is_a?(String) && raw.strip.starts_with?("{{")
      ansible_bool_value(yaml)
    end

    # Python truthiness of a RAW keyword value, before any boolean
    # conversion - ansible's callback export censors a skipped loop item's
    # result on `task.no_log` exactly as written, so `no_log: "false"` (a
    # non-empty string, and equally any `{{ ... }}` template) censors while
    # a literal `no_log: false` or `no_log: 0` does not (issue #1088,
    # live-verified vs 2.21.6).
    private def self.raw_python_truthy?(yaml : YAML::Any?) : Bool
      case raw = yaml.try(&.raw)
      when Nil    then false
      when Bool   then raw
      when Int    then raw != 0
      when Float  then raw != 0.0
      when String then !raw.empty?
      when Array  then !raw.empty?
      when Hash   then !raw.empty?
      else             true
      end
    end

    # A task's own become: wins over the play's -presence, not truthiness: an explicit
    # become: false must opt OUT of a play-level become: true (ansible-vault stat).
    private def self.resolve_become(task_hash : Hash(YAML::Any, YAML::Any), play : Play) : Bool
      given = parse_become_value(task_hash["become"]?)
      given.nil? ? play.become? : given
    end

    # The keywords Ansible resolves task > block > role > play as inherited
    # FieldAttributes, and whose values an import_tasks: line passes down to
    # the tasks it inlines. remote_user: rides that same chain (a
    # block-level one applies to every child task), and PlayContext
    # templates it as an operation of its own, so its value token must be
    # locatable for the deprecation a fact read inside it prints.
    AMBIENT_KEYWORD_ORIGINS = %w[become become_user become_flags remote_user]

    # Every such keyword a task/block/import mapping WROTE, paired
    # with its value token's position in *source_file*. Used to record the
    # ambient layer a parse window installs and to drop the entries an
    # inner statement shadows with its own value.
    private def self.ambient_keyword_origins(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(String, {String, Int32, Int32})?
      return nil unless source_file && source_map
      prefix = task_source_prefix(source_prefix, source_index)
      origins = Hash(String, {String, Int32, Int32}).new
      AMBIENT_KEYWORD_ORIGINS.each do |keyword|
        next unless task_hash[keyword]?
        next unless pos = source_map.at?("#{prefix}/#{keyword}")
        origins[keyword] = {File.expand_path(source_file), pos[0], pos[1]}
      end
      origins.empty? ? nil : origins
    end

    # The ambient become-origin layer of an inner parse window: the outer
    # window's entries stay for the keywords the inner statement did not
    # write (an outer import's become_user: still reaches a doubly-inlined
    # task), while the inner statement's own values replace them.
    private def self.merge_keyword_origins(inherited : Hash(String, {String, Int32, Int32})?, written : Hash(String, {String, Int32, Int32})?) : Hash(String, {String, Int32, Int32})?
      return inherited unless written
      return written unless inherited
      inherited.merge(written)
    end

    # Drops the ambient entries a statement's OWN become-family keywords
    # shadow - the task/block wrote its own value, so the chain must point
    # at that value (locatable in its own file) rather than at the line the
    # shadowed ambient value came from.
    private def self.drop_written_keyword_origins(origins : Hash(String, {String, Int32, Int32})?, task_hash : Hash(YAML::Any, YAML::Any)) : Hash(String, {String, Int32, Int32})?
      return nil unless origins
      kept = origins.reject { |keyword, _| task_hash[keyword]? }
      kept.empty? ? nil : kept
    end

    # A task's become-family keyword resolution: its own written value
    # wins, otherwise the enclosing parse window's ambient default applies
    # (play, or a block/import_tasks: statement that set one). The
    # inherited layer's source positions ride along for the keywords the
    # task took from it.
    private def self.apply_become_keywords(task : Task, task_hash : Hash(YAML::Any, YAML::Any), play : Play) : Nil
      task.inherited_become = play.become?
      task.inherited_become_expr = play.become_expr
      task.inherited_become_user = play.become_user
      task.inherited_become_flags = play.become_flags
      task.inherited_become_method = play.become_method
      task.become = resolve_become(task_hash, play)
      # A task that wrote no become: of its own takes the parse window's
      # ambient expression (play, block or import line), so the template is
      # rendered instead of the parse-time guess - see Play#become_expr.
      task.become_expr = task_hash["become"]? ? become_expr(task_hash) : play.become_expr
      task.become_explicit = !task_hash["become"]?.nil?
      task.become_invalid = task.become_explicit? ? invalid_bool_keyword_text(task_hash["become"]?) : play.become_invalid
      task.become_user = task_hash["become_user"]?.try { |v| safe_yaml_to_string(v) } || play.become_user
      task.become_flags = task_hash["become_flags"]?.try { |v| safe_yaml_to_string(v) } || play.become_flags
      task.become_method = task_hash["become_method"]?.try { |v| safe_yaml_to_string(v) } || play.become_method
      # no_log:'s origin was recorded with its value and must survive.
      no_log_origin = task.inherited_keyword_origins.try(&.["no_log"]?)
      task.inherited_keyword_origins = drop_written_keyword_origins(play.inherited_keyword_origins, task_hash)
      if no_log_origin
        task.record_keyword_origin("no_log", no_log_origin)
      end
    end

    # Companion to #resolve_become: the raw `{{ ... }}` text of a
    # task-level `become:`, if it was a templated expression rather than
    # a literal boolean - nil otherwise (including when become: is
    # absent, in which case the play's own literal become: applies with
    # no re-rendering needed). Kept separate from #resolve_become rather
    # than changing its return type, since most call sites only need the
    # Bool and this keeps that path unchanged.
    private def self.become_expr(task_hash : Hash(YAML::Any, YAML::Any)) : String?
      yaml = task_hash["become"]?
      return nil unless yaml
      raw = yaml.raw
      return nil unless raw.is_a?(String)
      raw.strip.starts_with?("{{") ? raw.strip : nil
    end

    # Companion to #resolve_become's family: parses a `timeout:` keyword
    # value - an integer literal (seconds) or a raw `{{ }}` expression
    # (resolved per host at execution time by the executor). Returns
    # {int, expr}: exactly one non-nil when the keyword is present,
    # {nil, nil} when absent. A non-numeric literal keeps {nil, nil}
    # (no limit) - Ansible's own post_validate rejects those, but the
    # executor's 0/absent no-limit path is the gentler degradation.
    # Public so RoleLoader's roles:-entry parser can share it verbatim.
    def self.parse_timeout_value(yaml : YAML::Any?) : {Int64?, String?}
      return {nil, nil} unless yaml
      if expr = template_expression(yaml)
        return {nil, expr}
      end
      {safe_yaml_to_string(yaml).strip.to_i64?, nil}
    end

    # A `throttle:` value plus the source position of the token itself -
    # the Origin real labels its dispatch-time int() abort with. *index* is
    # the entry's index in its containing list (a play in the playbook's
    # top-level list, or a task in its task list); *source_prefix* is the
    # enclosing path segment, "" at play scope.
    private def self.sourced_throttle_value(yaml : YAML::Any?, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32) : ThrottleValue
      value = ThrottleValue.from_yaml(yaml)
      return value unless value.written?
      return value unless source_file && source_map
      return value unless pos = source_map.at?("#{task_source_prefix(source_prefix, index)}/throttle")
      value.with_origin({File.expand_path(source_file), pos[0], pos[1]})
    end

    # The source position of a keyword's VALUE token, as parse-time
    # inheritance must carry it: a task that inherited `port:` from the
    # play or an enclosing block has no such line in its own file, and real
    # labels the conversion failure's chain at the site that wrote it.
    private def self.keyword_value_origin_tuple(source_file : String?, source_map : YamlSourceMap?, source_prefix : String, index : Int32, keyword : String) : {String, Int32, Int32}?
      return nil unless source_file && source_map
      return nil unless pos = source_map.at?("#{task_source_prefix(source_prefix, index)}/#{keyword}")
      {File.expand_path(source_file), pos[0], pos[1]}
    end

    # The value token of every entry in an `environment:` mapping, keyed by
    # env-var name - see Task#inherited_environment_origins. *prefix* is the
    # source-map path of the statement that WROTE the keyword (a play's own
    # index at play scope, a block's prefix+index in a task list), matching
    # how every other sourced keyword locates its token.
    #
    # Best-effort like every other source-map lookup: a host without a map,
    # or a string-form `environment: "{{ proxy_env }}"` (whose entries have
    # no tokens of their own), yields no origins, and reads inside those
    # entries stay silent instead of being pinned to the wrong line.
    private def self.environment_entry_origins(yaml : YAML::Any?, source_file : String?, source_map : YamlSourceMap?, prefix : String) : Hash(String, {String, Int32})
      origins = Hash(String, {String, Int32}).new
      return origins unless source_file && source_map
      return origins unless entries = yaml.try(&.as_h?)
      entries.each_key do |key|
        name = safe_yaml_to_string(key)
        next unless pos = source_map.at?("#{prefix}/environment/#{name}")
        origins[name] = {File.expand_path(source_file), pos[0]}
      end
      origins
    end

    # Ansible flattens nested tag lists (`tags: [[a, b], c]` -> a, b, c),
    # so a tag value may be an arbitrarily nested array; mapping the
    # top-level entries with `.as_s` raised on the nested form and the
    # whole task was skipped ("Cast from Array(YAML::Any) to String
    # failed"). Public so RoleLoader's role-tag parse shares it.
    def self.flatten_tag_list(yaml : YAML::Any) : Array(String)
      case yaml.raw
      when Array
        yaml.as_a.flat_map { |entry| flatten_tag_list(entry) }
      else
        [safe_yaml_to_string(yaml)]
      end
    end

    # The first with_subelements: term when it is a list/dict literal, or nil
    # for anything else (which reaches the lookup as the literal text
    # written). See Task#loop_subelements_literal.
    private def self.subelements_literal_term(term : YAML::Any?) : JSON::Any?
      return nil unless term
      return nil unless term.as_a? || term.as_h?
      JSON.parse(term.to_json)
    end

    # The with_subelements: keyword's lookup terms, in the shapes real's
    # Task._get_loop_items builds from the value: one term per YAML sequence
    # element, or ONE term plus the scalar marker for any other value. The
    # scalar marker is what keeps `"{{ [parents, 'key'] }}"` (the plugin's
    # two terms once resolved) distinct from `"{{ parents }}"` (one list
    # term, which the plugin refuses) - see Task#loop_subelements_terms.
    private def self.parse_subelements_source(task : Task, value : YAML::Any) : Nil
      if seq = value.as_a?
        task.loop_subelements_terms = seq.map { |term| JSON.parse(term.to_json) }
        # "" keeps the keyword recognizable as a loop source even when it
        # supplies no term at all (`with_subelements: []`), whose arity
        # refusal the plugin reports.
        task.loop_subelements_list = seq[0]?.try { |term| safe_yaml_to_string(term) } || ""
        task.loop_subelements_key = seq[1]?.try { |term| safe_yaml_to_string(term) }
        task.loop_subelements_literal = subelements_literal_term(seq[0]?)
      else
        task.loop_subelements_terms = [JSON.parse(value.to_json)]
        task.loop_subelements_scalar = true
        task.loop_subelements_list = safe_yaml_to_string(value)
        task.loop_subelements_key = nil
        task.loop_subelements_literal = nil
      end
    end

    private def self.safe_yaml_to_string(yaml : YAML::Any) : String
      case yaml.raw
      when String
        yaml.as_s
      when Bool
        yaml.as_bool.to_s
      when Int64, Int32
        # as_i64, not as_i: Int32 overflow silently dropped whole tasks (uid: 2147483659,
        # robertdebock.cve_2018_19788); YAML integers are not 32-bit bounded.
        yaml.as_i64.to_s
      when Float64
        yaml.as_f.to_s
      when Nil
        ""
      else
        yaml.to_s
      end
    end

    # Ansible's pct_to_int calls int() on each serial token, and a YAML
    # float or bool literal IS int-able - int(2.5) is 2 and int(True) is
    # 1, live-verified vs 2.21.6 (issue #1446) - so those literals have to
    # reach SerialBatches already reduced to that integer. Stringifying
    # them verbatim would instead hand it "2.5"/"true", which the same
    # conversion does crash on, but only when the playbook really wrote a
    # STRING (`serial: "2.5"` dies, `serial: 2.5` batches by two).
    private def self.serial_batch_token(entry : YAML::Any) : String
      case raw = entry.raw
      when Int64, Int32 then raw.to_s
      when Float64      then raw.finite? && raw.abs < Int64::MAX.to_f ? raw.to_i64.to_s : safe_yaml_to_string(entry)
      when Bool         then raw ? "1" : "0"
      else                   safe_yaml_to_string(entry)
      end
    end

    # A YAML scalar a set_fact value can carry a meaningful native type
    # for: any non-container whose raw parse produced String/Int/Float/
    # Bool/Nil. A String only counts when it is NOT a template - a quoted
    # `"{{ x }}"` is still a template (YAML quoting is YAML syntax, not
    # Jinja escaping), and templated values keep the executor's own
    # whole-span typing path. See the set_fact branch above for why.
    private def self.fact_literal_scalar?(value : YAML::Any) : Bool
      case raw = value.raw
      when String
        !(raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#"))
      when Int64, Int32, Float64, Bool, Nil
        true
      else
        false
      end
    end

    # The NATIVE_TYPED_PREFIX wire form of a literal scalar set_fact value:
    # the JSON encoding of the already-parsed YAML value, so the plugin's
    # existing prefix decode preserves the exact YAML type (see the set_fact
    # branch above). Strings go through Vault.maybe_decrypt first, matching
    # the generic stringify branch's own vault handling.
    private def self.fact_literal_wire_value(value : YAML::Any) : String
      json = case raw = value.raw
             when String
               Vault.maybe_decrypt(raw).to_json
             when Int64, Int32
               raw.to_s
             when Float64
               Krikri.encode_native_wire_json(JSON::Any.new(raw))
             when Bool
               raw.to_s
             else
               "null"
             end
      Krikri::NATIVE_TYPED_PREFIX + json
    end

    # One member of a parser comma-joined list param: non-string scalars
    # (ints/floats/bools/nils) ride the NON_STRING_PARAM_PREFIX marker so
    # their YAML type survives the strings-only wire (see the list branch
    # in #parse_module_params); everything else stringifies exactly as
    # before.
    private def self.marked_list_member(item : YAML::Any) : String
      case item.raw
      when Int64, Int32, Float64, Bool, Nil then Krikri::NON_STRING_MEMBER_PREFIX + item.to_json
      else                                       stringify_value(item)
      end
    end

    private def self.stringify_value(yaml : YAML::Any) : String
      case yaml.raw
      when String, Int64, Int32, Float64, Nil
        safe_yaml_to_string(yaml)
      when Bool
        # Python str() spelling ("True"/"False") - what the argspec
        # finalization puts on the wire for a str-typed option carrying a
        # native bool (see non_string_param_text's comment).
        begin
          python_bool_text(yaml.as_bool)
        rescue
          yaml.raw.to_s
        end
      when Array
        # A list of scalars (Ansible's `type: list, elements: str/int`)
        # stays comma-joined, the format every existing plugin's list
        # params already expect. A list of dicts (`elements: dict`, e.g.
        # docker_container's networks:) can't be represented that way at
        # all - comma-joining each element's own `yaml.to_json` Hash
        # output produces several JSON objects glued together with commas
        # and no wrapping brackets, which isn't valid JSON once there's
        # more than one element, and is indistinguishable from a single
        # scalar for exactly one - so it's emitted as a real JSON array
        # instead, decodable via `JSON.parse(json).as_a`.
        if yaml.as_a.any? { |item| item.raw.is_a?(Hash) }
          yaml.to_json
        else
          yaml.as_a.map { |item| stringify_value(item) }.join(",")
        end
      when Hash
        yaml.to_json
      when Time
        # A bare date/time scalar param (`lookup_url: 2026-03-10`) reaches
        # the strings-only wire through this fallback - YAML::Any#to_s
        # renders Time as Crystal's "2026-03-10 00:00:00 UTC", Python
        # str(date)/str(datetime) reads "2026-03-10"/"2026-03-10 00:00:00"
        # (see python_yaml_time.cr).
        Krikri.python_yaml_time_text(yaml.as_time)
      else
        yaml.to_s
      end
    end

    # Validate playbook structure
    def self.validate(playbook : Playbook) : Array(String)
      warnings = [] of String

      playbook.plays.each_with_index do |play, play_index|
        # Check for tasks
        if play.tasks.empty? && play.handlers.empty?
          warnings << "Play #{play_index + 1} '#{play.name}' has no tasks"
        end

        # Check for unimplemented plugins (recursing into block/rescue/always)
        flatten_tasks(play.tasks).each do |task|
          # A templated action:/local_action: module name only resolves at
          # run time (Task#templated_action) - the raw `{{ }}` text here is
          # expected, not an unimplemented plugin.
          next if task.templated_action
          # An unavailable_module task resolved to nothing - a
          # library/<name>.py source (runs via PythonModuleRunner) or a
          # plain unimplemented module (graceful runtime skip); skip it here.
          next if task.unavailable_module
          # An external module plugin (issue #1755) is a supported module
          # too; the registry is consulted exactly like AVAILABLE_PLUGINS.
          next if RuntimePluginRegistry.registered?(task.module_name)
          unless AVAILABLE_PLUGINS.includes?(task.module_name)
            warnings << "Task '#{task.name}' uses unimplemented plugin: #{task.module_name}"
          end
        end
      end

      warnings
    end

    # Get statistics about playbook
    def self.stats(playbook : Playbook) : Hash(String, Int32)
      stats = {
        "plays"        => playbook.plays.size,
        "tasks"        => 0,
        "handlers"     => 0,
        "modules_used" => 0,
      }

      modules = Set(String).new

      playbook.plays.each do |play|
        flat_tasks = flatten_tasks(play.tasks)
        flat_handlers = flatten_tasks(play.handlers)

        stats["tasks"] += flat_tasks.size
        stats["handlers"] += flat_handlers.size

        flat_tasks.each { |task| modules.add(task.module_name) }
        flat_handlers.each { |handler| modules.add(handler.module_name) }
      end

      stats["modules_used"] = modules.size
      stats
    end

    # Expands block: tasks into their nested tasks recursively, dropping
    # the "_block" pseudo-task entries. Ansible resolves modules only for
    # tasks actually reached (see TaskExecutor#reachable_unavailable_modules).

    private def self.flatten_tasks(tasks : Array(Task)) : Array(Task)
      tasks.flat_map do |task|
        if task.block?
          flatten_tasks(task.block_tasks || [] of Task) +
            flatten_tasks(task.rescue_tasks || [] of Task) +
            flatten_tasks(task.always_tasks || [] of Task)
        elsif task.include_tasks? || task.include_role?
          # Dynamic: the included content (and even the file path/role
          # name, which may be templated) isn't known until this task
          # actually runs, so there's nothing to flatten into and nothing
          # to warn about as an "unimplemented plugin" here.
          [] of Task
        elsif task.include_vars? || task.meta? || task.validate_argument_spec?
          # Controller-side pseudo-modules (see their own Task field
          # comments) - never a real plugin binary, so never checked
          # against AVAILABLE_PLUGINS.
          [] of Task
        else
          [task]
        end
      end
    end
  end
end
