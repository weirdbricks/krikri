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

    # `debugger:` at task scope - see Play#debugger.
    property debugger : String? = nil

    # A LITERAL debugger: value outside ansible's fixed choice list -
    # issue #2922. Real's _post_validate_debugger refuses it before the
    # task runs.
    property debugger_invalid : String? = nil
    # Every value-checked keyword this task sees - see InheritedKeyword.
    property inherited_invalid : Hash(String, InheritedKeyword) = Hash(String, InheritedKeyword).new
    # The raw text of each templated keyword in effect for this task (play,
    # block, then its own), for the post-validation that has to template all
    # of them whether or not anything reads the value. *parent_* is without
    # the task's own, which is what an include hands down to its children.
    property templated_keywords : Hash(String, String) = Hash(String, String).new
    property parent_templated_keywords : Hash(String, String) = Hash(String, String).new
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
    # Ad-hoc CLI task provenance (bin/krikri): real tags its synthesized task
    # dict with Origin(<adhoc '<module>' task>) and renders the dict as the
    # [ERROR] Origin body, while the module name and args carry
    # Origin(<CLI option '-m'/'-a'>) instead of a playbook source position
    # (issue #3624). nil for every playbook task.
    property adhoc_module_spelling : String? = nil
    property adhoc_task_repr : String? = nil
    property adhoc_args : Hash(String, JSON::Any)? = nil

    def adhoc_cli? : Bool
      !@adhoc_module_spelling.nil?
    end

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

    # ignore_errors: for failures BEFORE keyword post-validation (when:/loop-source
    # errors): only a literal bool counts (strategy's isinstance guard; issue #1227),
    # never a re-rendered template - those failures never reach post-validation.
    def ignore_errors_before_keyword_templating? : Bool
      ignore_errors_kw.expr.nil? && ignore_errors_kw.value?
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

    # Convenience for krikri's own synthetic tasks/tests that build string tags.
    def tags=(values : Array(String)) : Nil
      @tags = values.map { |value| Tag.new(value) }
    end

    property tags : Array(Tag)
    # Tags inherited from outside the task (play/block/roles:/import_*), written by
    # TagFilter at every selection point; dynamic-include children inherit these
    # plus apply: tags, never the statement's own tags (live-verified vs 2.19.11).
    property inherited_tags : Array(Tag)
    # True for tasks loaded from a HANDLER (and for everything such a
    # load nests further down): Ansible never tag-filters handlers or
    # anything a handler includes - a `never`-tagged handler runs when
    # notified under a plain invocation, and an inner `never` task in a
    # handler's include_tasks: file ran under --tags zzz (live-verified
    # vs 2.19.11). Set at the handler include path and propagated by the
    # executor's runtime filter so nested includes stay exempt.
    property? tag_exempt : Bool = false
    # loop_control.index_var: exposes the zero-based loop index under this name
    # for results[index] lookups against the current item.
    property index_var : String?
    property loop_control_templates : Hash(String, String)? = nil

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
    # Which section of its play a top-level task came from. Handlers are
    # flushed at the end of each one.
    enum Section
      PreTasks
      Tasks # roles: and tasks:
      PostTasks
    end

    property section : Section = Section::Tasks

    # The connection: of the closest enclosing block that has one.
    property block_connection : String? = nil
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
    # Top-level role params (a `roles:` entry's non-keyword keys and a
    # meta/main.yml dependency's own params, plus the declaring chain's
    # params). Ansible ranks these at its "role params" tier, above
    # include_vars/set_fact/registered and task vars, below include
    # params/extra/magic vars - so they live apart from role_vars.
    property role_params : Hash(String, JSON::Any)? = nil
    @role_vars : Hash(String, JSON::Any)? = nil
    # role_vars is propagated to nested block/include tasks by
    # TaskExecutor#propagate_role_context (a file another issue owns); this
    # registry lets the setter carry the invocation's role params along
    # without requiring that propagation site to know about the new field.
    @@role_params_by_vars = {} of UInt64 => {Hash(String, JSON::Any), Hash(String, JSON::Any)}

    def self.register_role_params(role_vars : Hash(String, JSON::Any), params : Hash(String, JSON::Any)) : Nil
      return if params.empty?
      @@role_params_by_vars[role_vars.object_id] = {role_vars, params}
    end

    def role_vars : Hash(String, JSON::Any)?
      @role_vars
    end

    def role_vars=(value : Hash(String, JSON::Any)?) : Nil
      @role_vars = value
      if value && (entry = @@role_params_by_vars[value.object_id]?) && entry[0].same?(value)
        @role_params = entry[1]
      end
    end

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
    property include_apply_templated_keywords : Hash(String, String)? = nil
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
    property include_apply_tags : Array(Tag)?
    # The apply mapping's tags VALUE token - real builds the include's
    # implicit apply-Block only when the include actually runs, so its
    # reserved-tagnames warning (if any) prints then, not at load.
    property include_apply_tags_origin : {String, Int32, Int32}? = nil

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
    property dict_role_tags : Array(Tag)?
    property dict_role_when : String?

    def initialize(@name : String, @module_name : String)
      @params = Hash(String, String).new
      @vars = Hash(String, JSON::Any).new
      @tags = [] of Tag
      @inherited_tags = [] of Tag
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
