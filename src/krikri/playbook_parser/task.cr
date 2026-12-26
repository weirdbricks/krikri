require "../playbook_parser"

module Krikri
  # Represents a single task in a playbook
  class Task
    property name : String
    property module_name : String
    # Keyword families decomposed into sub-structs (issue #3283): each
    # family (port:, timeout:, become:, loop sources, include_*/validate
    # args) lives only in its *_kw struct; call sites use
    # task.<family>_kw.<field> directly and there are no flat Task shims.
    getter port_kw : PortKeywords = PortKeywords.new
    getter timeout_kw : TimeoutKeywords = TimeoutKeywords.new
    getter ignore_errors_kw : IgnoreErrorsKeywords = IgnoreErrorsKeywords.new
    getter check_mode_kw : CheckModeKeywords = CheckModeKeywords.new
    getter diff_mode_kw : DiffModeKeywords = DiffModeKeywords.new
    getter become_kw : BecomeKeywords = BecomeKeywords.new
    getter loop_kw : LoopKeywords = LoopKeywords.new
    getter include_vars_kw : IncludeVarsKeywords = IncludeVarsKeywords.new
    getter include_role_kw : IncludeRoleKeywords = IncludeRoleKeywords.new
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
    # Raw text of a `port:` value real's int conversion refuses - the
    # executor fails the task with ansible's "could not be converted to
    # 'int'" keyword error when it runs (a skipped task never validates).
    # The file/line/col of the `port:` VALUE token that supplied the value
    # above - the task's own, or the enclosing block's/play's when
    # inherited. Real labels a port conversion failure's chain at that
    # token, and the child's own file need not contain one at all.
    # What the parent chain supplies when this task's own templated port:
    # resolves to omit; real's Base.post_validate_attribute resets to the
    # inherited value/default on AnsibleValueOmittedError.
    # `debugger:` at task scope - see Play#debugger.
    property debugger : String? = nil

    # `timeout:` - the per-task wall-clock limit in seconds (ansible-core's
    # TASK_TIMEOUT: the controller fails the task once it runs longer than
    # this). 0/absent means no limit. Templated values keep their raw
    # `{{ }}` text in timeout_expr and resolve per host at execution time,
    # the same deferred shape `become_expr`/`check_mode_expr` use.
    # Python repr of a LITERAL timeout: value ansible's int conversion
    # refuses (`timeout: abc`, `timeout: 1.5`) - issue #2922. Like
    # port_invalid, the task fails with ansible's "could not be converted
    # to 'int'" keyword error when it runs; a skipped task never validates.
    # The file/line/col of the `timeout:` VALUE token supplying the value
    # above - the task's own, or an enclosing block's/play's when inherited
    # (real labels a timeout conversion failure's chain at that token).
    # Parent-chain fallback when a templated timeout: resolves to omit
    # (real resets the FieldAttribute to its inherited/default value).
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

    # Whether the task WROTE its own ignore_errors: (vs inheriting the
    # default) - block: children inherit the block's value only when they
    # define none of their own, and without this marker an explicit
    # `ignore_errors: false` on a child is indistinguishable from the
    # default false, so the block's value would clobber it either way.
    # Raw `{{ ... }}` text when ignore_errors: is a templated expression
    # rather than a literal boolean (`dj-wasabi.telegraf`'s own
    # `ignore_errors: "{{ ansible_check_mode }}"`, whose parse-time
    # fallback guess below is wrong on Ansible runs - see
    # TaskExecutor#resolve_task_ignore_errors, which re-renders this
    # against live vars (ansible_check_mode is bound there) and
    # overrides the guess, the same deferred-evaluation shape
    # check_mode_expr/become_expr use).
    # Python repr of a LITERAL ignore_errors: value ansible's boolean()
    # refuses (`ignore_errors: maybe`, `ignore_errors: 2`) - issue #2922.
    # Real post-validates it with the rest of the keywords before the
    # module runs, so the task fails instead of running with the value
    # silently read as "no".
    # Parent-chain fallback when this task's own templated ignore_errors:
    # resolves to omit - real keeps the inherited value instead of the
    # parse-time guess.

    # ignore_errors: for failures BEFORE keyword post-validation (when:/loop-source
    # errors): only a literal bool counts (strategy's isinstance guard; issue #1227),
    # never a re-rendered template - those failures never reach post-validation.
    def ignore_errors_before_keyword_templating? : Bool
      ignore_errors_kw.expr.nil? && ignore_errors_kw.value?
    end

    # Raw `{{ ... }}` text when check_mode: is a templated expression
    # rather than a literal boolean - same deferred-evaluation shape
    # `become_expr` uses, and evaluated in TaskExecutor#
    # resolve_task_check_mode against live vars.
    # Parent-chain fallback when this task's own templated check_mode:
    # resolves to omit (real resets to the inherited value/default).
    # Raw `{{ ... }}` text when diff: is a templated expression rather
    # than a literal boolean - same deferred-evaluation shape
    # check_mode_expr uses, resolved against live vars at execution time
    # (TaskExecutor#resolve_task_diff_mode).
    # Parent-chain fallback when this task's own templated diff: resolves
    # to omit (real resets the attribute to its inherited value/default,
    # the same set_to_context path check_mode takes - issue #3292).
    # Raw text of a task-level `check_mode:`/`diff:` literal that ansible's
    # boolean() post-validation refuses (issue #735: `diff: banana`,
    # `diff: 2`). Real fails the TASK with "Error processing keyword
    # 'diff': The value 'banana' could not be converted to 'bool'." at
    # keyword-validation time. Recorded here instead of raising at parse
    # time so play/block/include-apply scopes keep their lenient behavior,
    # and the executor can fail the task with the same keyword-failure
    # shape become:'s non-bool error uses.
    # Raw `{{ ... }}` text when become: is a templated expression rather
    # than a literal boolean (ansible-community.ansible-vault's own
    # `become: "{{ vault_privileged_install }}"`, defaulting false).
    # `become` above still holds a best-effort parse-time guess (used as
    # a fallback if this can't be rendered for some reason), but the
    # executor re-renders and overrides it at execution time, once real
    # host/role vars are available - parse time never has that context.
    # Raw text of a become: value ansible's boolean() refuses - whether the
    # task wrote it or inherited it from the play's own become: (or an
    # enclosing block/import line). Real post-validates the keyword before
    # any action plugin runs, so an unconvertible value fails every task it
    # reaches (issue #1497).
    # Whether the task wrote its own become: - a play/block/import value
    # only reaches the tasks that did not.
    # Parent-chain fallback when a task-level templated become-family
    # keyword resolves to omit - real resets the attribute to the
    # inherited value/default on AnsibleValueOmittedError.
    # Raw `become_flags:` keyword text (Ansible appends it to the sudo
    # become plugin's fixed argument set); templating happens at execution
    # time, like become_user's.
    # Raw `become_method:` keyword text - the become PLUGIN ansible picks
    # (default `sudo`), which decides the whole escalation command line.
    # Templated per host at execution time, like become_user's.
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
    # Loop items already resolved at parse time (loop:, with_items:,
    # with_dict:, with_nested:, with_sequence:, with_indexed_items:).
    # True only when loop_items came from a literal with_items: array
    # (not loop:, which has no such behavior). Ansible's with_items:
    # implicitly applies flatten(levels=1) across ALL rendered elements -
    # `with_items: ["{{ list_a }}", "{{ list_b }}"]` where each renders to
    # its own list yields one iteration per INNER element (list_a's items
    # then list_b's items), not one iteration per outer element holding a
    # whole list as `item`. Found via nicolai86.prepare-release's own
    # `with_items: ["{{ default_directories }}", "{{ directories }}"]`.
    # with_fileglob patterns, resolved at execution time (needs {{ vars }}
    # substitution and filesystem access, neither available at parse time).
    # with_file: entries - unlike with_fileglob (a pattern to match
    # filenames), each entry names a specific file whose CONTENT becomes
    # `item` (Ansible's `file` lookup plugin). Resolved at execution
    # time for the same reasons as loop_fileglob (needs {{ vars }}
    # substitution and filesystem access, plus role_path for a relative
    # entry - conventionally searched under the role's own files/ dir).
    # with_first_found candidate paths, resolved at execution time for the
    # same reasons as loop_fileglob. Unlike a glob this yields at most one
    # item - the first candidate that exists. loop_first_found_skip is the
    # `skip: true` form, which makes "none of them exist" a skipped task
    # rather than an error.
    # true only for the scalar string form (`with_first_found: "{{ var }}"`
    # - parse_first_found wraps it into a one-element list, so the executor
    # couldn't otherwise tell it apart from a one-element literal list).
    # The distinction decides WHERE the undefined-ness of a reference is
    # surfaced: Ansible templates the keyword's own value strictly
    # (a scalar `{{ undefined_var }}` source fails the task), but hands a
    # literal list's candidate strings to the first_found lookup plugin,
    # which templates each term leniently - an undefined reference inside a
    # list candidate renders to nothing and just never matches a file.
    # with_first_found:'s own paths: sub-key (as opposed to the
    # lookup('first_found', {files:, paths:})/query() function-call
    # idiom, which already threads paths: through via evaluate_first_found
    # since it goes through a raw hash, not this dedicated keyword parser).
    # loop:/with_items:/with_dict:/with_nested:/with_indexed_items: given as
    # a Jinja variable reference ("{{ some_var }}") rather than a literal
    # inline list/dict. Unresolvable at parse time since the YAML value is
    # just a scalar string until the variable context exists, so the raw
    # source keyword and template string are carried for the executor to
    # resolve at execution time (mirrors loop_fileglob).
    # Which keyword carried a LITERAL loop list (`loop:` vs `with_items:`).
    # loop_template_kind only marks loop sources that need templating, but
    # the executor's undefined-item Origin reporting must still land under
    # the keyword that actually holds the failing list element - ansible
    # reports `with_items:` there, not its generic `loop:` default
    # (live-verified vs 2.19.11, issue #228).
    # with_sequence:'s term list, resolved at execution time. The loop form
    # is a query() over the sequence lookup, so real interpolates the terms
    # and runs the plugin's argument parsing per host; carrying the list
    # (one term per YAML sequence element) lets the executor report the
    # plugin's refusals as TASK failures (issue #2804).
    # True when those terms came from the SCALAR source form. Real templates
    # a scalar source with resolve_to_container, so a template resolving to a
    # list becomes the plugin's term list; a list element resolving to a list
    # stays ONE list term (and is refused as such) - two different shapes.
    # Set when a with_sequence term is not TEXT at all (`with_sequence: 5`
    # is a tagged int to real): the plugin's TypeError, already worded,
    # is raised at execution time.
    # True only for the one-element-array template form, which leniently flattens
    # a scalar resolution to one item; the direct scalar form hard-fails on
    # non-list resolution (live-verified vs 2.19.12, round174 11a/11c).
    # with_community.general.flattened sources, kept as their raw task
    # values. Each is ordinarily a `{{ some_list_var }}` reference to a
    # list; like loop_fileglob/loop_first_found they can only be resolved at
    # execution time once the variable context exists, so the parser stores
    # them verbatim and TaskExecutor flattens the resolved lists. A literal
    # nested list term (`with_flattened: [[1,2], [3]]`) keeps its YAML
    # shape because the flattened lookup RECURSES into it - flattening the
    # serialized "[1, 2]" text instead bound two strings as loop items
    # where real iterates 1, 2, 3 (issue #2757).
    # Templated with_nested: sources as raw strings (literal sub-arrays as JSON):
    # factor sizes are only knowable at run time, resolved by
    # TaskExecutor#resolve_loop_nested (cf. loop_flattened).
    # with_together: given as an array whose entries include `{{ ... }}`
    # -templated scalars (the classic `with_together: ["{{ users }}",
    # "{{ groups }}"]` shape, manala.accounts's own manala_accounts_users
    # pairing). Same defer-until-runtime design as loop_nested_sources
    # right above: the zip's row count is only knowable once the variable
    # context exists (a source var's real length, including zero - the
    # role defaults both to empty lists), so the raw source strings are
    # kept here and resolved + zipped by TaskExecutor#resolve_loop_together.
    # with_dict: given as a LIST whose elements are not all dictionaries.
    # The list is the dict lookup plugin's own terms, and a non-Mapping term
    # fails the task at runtime with that lookup's type refusal (a shaped
    # [ERROR] block only the executor can emit), so an all-dictionary list
    # resolves at parse time but this shape keeps the raw terms for
    # TaskExecutor#resolve_loop_dict_terms, like loop_nested_sources's
    # defer-until-runtime design.
    # with_subelements: the raw list template (usually a `{{ registered_var
    # .results }}` reference) and the subelement key. Both kept verbatim and
    # resolved at execution time once the variable context + registered vars
    # exist.
    # The first term when it was written as an inline list/dict literal
    # (`with_subelements: [[{name: a, sub: [x]}], sub]`). Ansible hands an
    # untemplated term to the lookup unchanged, and a list or dict is legal
    # input there - only a scalar is refused. The string form above loses
    # the container shape (safe_yaml_to_string renders it as a repr), so the
    # parsed value is kept here for the executor to iterate directly.
    # Every lookup TERM the keyword's value supplies, in order and with its
    # YAML shape: a YAML sequence gives one term per element, any other value
    # is ONE term. Kept whole because ansible templates each term and hands
    # the list to the subelements plugin, whose own arity and type refusals
    # are the errors it reports - a source that omits the subkey must reach
    # the plugin, not fall out of the loop machinery as a non-loop run
    # (issue #2830).
    # A non-sequence source is resolved as ONE whole template expression
    # before it becomes a term list (templar.resolve_to_container), so
    # `"{{ [parents, 'key'] }}"` is the plugin's two terms while
    # `"{{ parents }}"` is one list term and is refused. A YAML sequence is
    # never resolved that way, so its elements stay separate terms even when
    # one renders to a list.
    # with_community.general.filetree sources - the directories to walk,
    # kept as their raw ({{ }}-unsubstituted) strings since a source is
    # ordinarily `{{ role_path }}/templates/<something>` and can only be
    # resolved at execution time once the variable context exists. See
    # FiletreeLookup for the real lookup-plugin semantics the executor's
    # resolve_loop_filetree hands these to.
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
    # The keyword's value was not a YAML sequence: only then does a list the
    # term resolves to supply the lookup's terms itself.
    # loop_control.loop_var - the variable name the loop item is exposed
    # under (Ansible default "item"). Roles like dev-sec os_hardening set
    # `loop_control: { loop_var: mount }` so an include_tasks/loop can refer
    # to `mount.path`, `mount.owner`, etc. rather than always `item`. Kept
    # verbatim and resolved at execution time; nil means the default "item".
    # The deprecation tag on the loop item a looped include_tasks: loaded
    # this task from: the loop variable name and the key/index paths whose
    # values are a top-level fact's own value. propagate_include_loop_binding
    # copies the already-rendered item into Task#vars so the included task
    # can read it; without the tag riding along, a read inside the included
    # file resolved plain data and printed no INJECT_FACTS_AS_VARS block
    # (issue #3019).
    # loop_control.index_var: exposes the zero-based loop index under this name
    # for results[index] lookups against the current item.
    property index_var : String?

    # loop_control.label - what the per-item result line shows instead of
    # the raw item, e.g. `label: "{{ item.name }}"` to keep a big dict
    # out of the output.
    # loop_control.extended - exposes the `ansible_loop` dict (index,
    # first/last, allitems, nextitem/previtem, ...) for the iteration.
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
    # The raw `hash_behaviour:` value (templated, so resolved at run time) -
    # `merge` combines the freshly loaded dict with what the variables
    # already held, anything else (including `replace`) overwrites. See
    # TaskExecutor#include_vars_apply_hash_behaviour.
    # The task-argument key ansible-core pins its Origin on for a top-level
    # fact read inside include_vars's own path: the free-form statement's
    # `include_vars:` key, `file:` in the mapping form, `dir:` for dir mode
    # (live-verified against 2.21.6 - each names that value's own column).
    # The path is templated by the executor rather than the generic task-arg
    # finalization, so the key has to be kept from parse time.
    # dir:-mode parameters (Ansible's include_vars directory form,
    # the Ansible module) - include_vars_dir is
    # the (possibly templated) directory to load every vars file from;
    # include_vars_depth is the raw `depth:` string (templated, resolved
    # at run time - Ansible's depth: 0 default means UNLIMITED
    # recursion, depth: 1 means top-level files only); files_matching/
    # ignore_files/extensions/ignore_unknown_extensions mirror the
    # module's own options. The executor's execute_include_vars_dir
    # owns the details.
    # 2.20 made a non-list `extensions:` an error ("The 'extensions'
    # option must be a list."); a bare string used to be wrapped into a
    # one-element list silently.
    # 2.20 deprecated a bare-string `ignore_files:` (still accepted, one
    # deprecation warning per run) - removed in 2.24.
    # The first include_vars: argument Ansible's action-level validation
    # loop rejects ("<key> is not a valid option in include_vars"), and
    # whether a file:-style key appears beside a dir:-style key (the
    # "You are mixing file only and dir only arguments" failure). Both
    # fire at RUN time in Ansible, never at parse - see
    # execute_include_vars.
    # Python type name of a truthy non-string include_vars file:/dir: value: the
    # plugin crashes with it before any str() copy (live-verified vs 2.21.6);
    # falsy non-strings are discarded ({nil} needle). nil for string values.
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
    # tasks_from: - loads tasks/<name>.yml instead of tasks/main.yml.
    # Common in collection-shipped "shared logic" roles (e.g.
    # prometheus.prometheus's own _common role, invoked repeatedly by
    # every exporter role with a different tasks_from: per call - one
    # role directory, several distinct task-file entry points).
    # vars_from: - loads vars/<name>.yml instead of vars/main.yml as the
    # role's own vars. Issue #128 found krikri parsed (and validated) the
    # key but discarded it, so a role gated on a var defined only in the
    # alt vars file failed its `when:` as undefined while Ansible passed.
    # defaults_from: - loads defaults/<name> instead of defaults/main.yml
    # (real's Role._load_role_yaml('defaults', main=from_files['defaults'])),
    # so the role's defaults/main.yml is not read at all. handlers_from:
    # does the same for handlers/. Issue #2566: both keys were parsed and
    # validated but never applied, so a role invoked that way ran with the
    # wrong defaults - or failed on a handler only handlers/<name> defines.
    # The enclosing play's `collections:` at parse time - the runtime
    # include_role search-path display carries that prefix (live-verified
    # vs 2.19.11), but the executor only has the task, not the play.
    # The play's AnsibleCollectionConfig.default_collection at parse time,
    # for the same reason: a runtime include_role:/import_role: resolves a
    # bare name inside that collection (real's IncludeRole passes its own
    # collections list, which _ensure_default_collection heads with it).
    # The `name:` (or `role:`) value's own line/column inside the task's
    # source - the runtime role-not-found failure's Origin block points
    # there, not at the task's first key (live-verified vs 2.19.11).
    # For an include_role: whose `loop:` is a literal YAML sequence, each
    # entry's own line/column. Real's looped role-not-found Origin points
    # at the failing ITEM's position, not the name: value (live-verified
    # vs 2.19.11). nil when the loop is not a literal sequence.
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
    # A DYNAMIC include_role: whose name/role: value is present but NOT a
    # string - real's IncludeRole.load only requires the KEY to exist, the
    # type check happens later in RoleInclude.load ("Invalid role
    # definition."), which for the dynamic form runs at RUN time, after the
    # task banner has printed (issue #761). Holds the raw value (as JSON)
    # so the executor can abort the run the way real's escaped exception
    # does; a static import_role:'s same value refuses the whole playbook
    # at parse time instead (see parse_include_role) and never reaches the
    # executor.
    # The include_role: directive's own args AS WRITTEN (name/tasks_from/
    # vars_from/apply/allow_duplicates/...), unrendered. Ansible's IncludeRole
    # result carries them back out under `include_args` - but RENDERED, per
    # invocation (live-verified vs 2.19.11: `name: "{{ rn }}"` registers
    # include_args.name as the resolved role name) - so the executor renders
    # each value when it builds the registered result (issue #888).
    # public:/allow_duplicates: as CONVERTED to bool at parse time (the
    # executor needs the converted value, not the raw YAML - `public:
    # "false"` and `public: 0` are private in real, which converts
    # through its bool table before deciding). nil when unwritten (the
    # role default then applies); a TEMPLATED value keeps its raw string
    # in the corresponding property below and is converted per host.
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
    # True only on the role-synthesized validate_argument_spec task. Real
    # never templates that task's banner name: its `name` is built in
    # Python (Role._create_validation_task), not read from YAML, so under
    # 2.19's template-trust model it is never trusted as a template -
    # a short_description containing `{{ role_name }}` (trallnag.endlessh,
    # issue #856) or even the always-defined `{{ inventory_hostname }}`
    # banners RAW, with no `<< error >>` marker rewriting or warning. A
    # user-written validate_argument_spec task's `name:` comes from YAML
    # and templates normally, so this must only ride the synthesized one.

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
    # Inline-only: an `argument_spec:` written as a Jinja STRING (the
    # real-world form
    # `"{{ (lookup('ansible.builtin.file', role_path ~ '/meta/argument_specs.yml') | from_yaml).argument_specs.main.options }}"`)
    # is resolved at EXECUTION time with the task's vars context - a
    # literal dict is pre-parsed into validate_argument_spec_options
    # instead and this stays nil.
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
    # Inline-only: the task's own `provided_arguments:` dict (literal
    # form). These override same-named vars in the vars context
    # (combine_vars order) and are templated at execution time.
    # Inline-only: a `provided_arguments:` written as a JINJA STRING,
    # kept raw for execution-time resolution (a template resolving to a
    # mapping validates normally; any other resolved type fails the
    # action plugin's dict check).
    # Inline-only: the Python class name for a literal non-mapping
    # `provided_arguments:` (int/list/null/...). Real's action plugin
    # checks its type right after argument_spec's, before any option
    # validation (live-verified vs 2.19.11: an explicit null is
    # `<class 'NoneType'>`, ints/lists the _AnsibleTagged* subclasses).
    # Inline-only: the task's own action args (task keywords excluded, in
    # YAML order) when the task has NO `argument_spec:` key at all. Real's
    # action plugin raises '"argument_spec" arg is required in args: <dict
    # repr>' for that shape; the executor reproduces the repr from here.
    # The play-level validate_argspec: keyword's implicit task, set on the
    # synthetic task the parser inserts at the front of the play's tasks.
    # True only for the task PlayIterator synthesizes from a play's
    # validate_argspec: keyword: its banner is built in Python (so never
    # templated), its error repr carries a leading name key, and
    # --list-tasks/--list-tags never list it (real lists Play.tasks, before
    # the iterator builds the setup block).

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
end
