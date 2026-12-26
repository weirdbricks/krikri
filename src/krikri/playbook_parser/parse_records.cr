require "../playbook_parser"

module Krikri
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

  # The shared parse-path bundle (issue #3282): every task/play helper
  # used to thread play/file_dir/known_vars/role_path/playbook_dir/
  # source_file/source_map/source_prefix/handler (+ the per-task index)
  # as 10-13 positional arguments, and several call sites passed
  # playbook_dir twice (once as file_dir, once as playbook_dir), easy to
  # desync. One record now travels instead; `with` derives the per-call
  # variants (child file, block known-vars, per-task index). A nil
  # argument to `with` keeps the current value; that is only ever
  # exercised where the caller wants the ambient value anyway (block
  # children inherit role_path/playbook_dir/source_file/source_map/
  # handler untouched, and their known_vars is the block's merged vars
  # built fresh - never another context's). No call site needs to
  # clear a field back to nil: a child file (in_file) always sets a
  # fresh source_file/source_map and resets source_prefix/index. The public
  # `parse_tasks` signature is unchanged (external callers in
  # role_loader/task_executor keep working); internal call sites use
  # the context form. `play` is carried for completeness (helpers that
  # take it explicitly today keep doing so - it is the one field some
  # paths genuinely swap, e.g. a play parsed mid-import).
  record ParseContext,
    play : Play? = nil,
    file_dir : String = "",
    known_vars : Hash(String, JSON::Any)? = nil,
    role_path : String? = nil,
    playbook_dir : String? = nil,
    source_file : String? = nil,
    source_map : YamlSourceMap? = nil,
    source_prefix : String = "",
    handler : Bool = false,
    source_index : Int32 = 0 do
    def with(
      file_dir : String? = nil,
      known_vars : Hash(String, JSON::Any)? = nil,
      role_path : String? = nil,
      playbook_dir : String? = nil,
      source_file : String? = nil,
      source_map : YamlSourceMap? = nil,
      source_prefix : String? = nil,
      handler : Bool? = nil,
      source_index : Int32? = nil,
    ) : ParseContext
      ParseContext.new(
        play: play,
        file_dir: file_dir || self.file_dir,
        known_vars: known_vars || self.known_vars,
        role_path: role_path || self.role_path,
        playbook_dir: playbook_dir || self.playbook_dir,
        source_file: source_file || self.source_file,
        source_map: source_map || self.source_map,
        source_prefix: source_prefix || self.source_prefix,
        handler: handler.nil? ? self.handler : handler.as(Bool),
        source_index: source_index || self.source_index)
    end

    # The context for tasks parsed from a DIFFERENT file than this one
    # (a static import_tasks: splice): fresh file_dir/source_file/
    # source_map, the child file's own source prefix (""), and the
    # per-task index reset - everything except play/role_path/
    # playbook_dir/handler carries over.
    def in_file(
      file_dir : String,
      known_vars : Hash(String, JSON::Any)? = nil,
      source_file : String? = nil,
      source_map : YamlSourceMap? = nil,
    ) : ParseContext
      ParseContext.new(
        play: play,
        file_dir: file_dir,
        known_vars: known_vars,
        role_path: role_path,
        playbook_dir: playbook_dir,
        source_file: source_file,
        source_map: source_map,
        source_prefix: "",
        handler: handler,
        source_index: 0)
    end
  end

  # A `block:`'s own `when:` clauses as the tasks nested inside it - and the
  # tasks its dynamic includes load at run time - evaluate them. See
  # Task#block_inherited_when.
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
  # keeps its fields/defaults in one place; Task exposes only task.<family>_kw.
  class PortKeywords
    # `port:` at task scope - see Play#port. Parse-time inheritance has
    # already folded the nearest block/play value in when the task wrote
    # none (ansible's FieldAttribute chain), and a templated value keeps
    # its raw text in #expr for execution-time rendering.
    property value : Int32? = nil
    property expr : String? = nil
    # Raw text of a `port:` value real's int conversion refuses - the
    # executor fails the task with ansible's "could not be converted to
    # 'int'" keyword error when it runs (a skipped task never validates).
    property invalid : String? = nil
    # The file/line/col of the `port:` VALUE token that supplied the value
    # in #value - the task's own, or the enclosing block's/play's when
    # inherited. Real labels a port conversion failure's chain at that
    # token, and the child's own file need not contain one at all.
    property origin : {String, Int32, Int32}? = nil
    # What the parent chain supplies when this task's own templated port:
    # resolves to omit; real's Base.post_validate_attribute resets to the
    # inherited value/default on AnsibleValueOmittedError.
    property inherited_value : Int32? = nil
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
  end

  class TimeoutKeywords
    # `timeout:` - the per-task wall-clock limit in seconds (ansible-core's
    # TASK_TIMEOUT: the controller fails the task once it runs longer than
    # this). 0/absent means no limit. Templated values keep their raw
    # `{{ }}` text in #expr and resolve per host at execution time,
    # the same deferred shape the `become:`/`check_mode:` expressions use.
    property value : Int64? = nil
    property expr : String? = nil
    # Python repr of a LITERAL timeout: value ansible's int conversion
    # refuses (`timeout: abc`, `timeout: 1.5`) - issue #2922. Like
    # PortKeywords#invalid, the task fails with ansible's "could not be converted
    # to 'int'" keyword error when it runs; a skipped task never validates.
    property invalid : String? = nil
    # The file/line/col of the `timeout:` VALUE token supplying the value
    # in #value - the task's own, or an enclosing block's/play's when inherited
    # (real labels a timeout conversion failure's chain at that token).
    property origin : {String, Int32, Int32}? = nil
    # Parent-chain fallback when a templated timeout: resolves to omit
    # (real resets the FieldAttribute to its inherited/default value).
    property inherited_value : Int64? = nil
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
  end

  class IgnoreErrorsKeywords
    property? value : Bool = false
    # Whether the task WROTE its own ignore_errors: (vs inheriting the
    # default) - block: children inherit the block's value only when they
    # define none of their own, and without this marker an explicit
    # `ignore_errors: false` on a child is indistinguishable from the
    # default false, so the block's value would clobber it either way.
    property? explicit : Bool = false
    # Raw `{{ ... }}` text when ignore_errors: is a templated expression
    # rather than a literal boolean (`dj-wasabi.telegraf`'s own
    # `ignore_errors: "{{ ansible_check_mode }}"`, whose parse-time
    # fallback guess (#value) is wrong on Ansible runs - see
    # TaskExecutor#resolve_task_ignore_errors, which re-renders this
    # against live vars (ansible_check_mode is bound there) and
    # overrides the guess, the same deferred-evaluation shape
    # CheckModeKeywords#expr/BecomeKeywords#expr use).
    property expr : String?
    # Python repr of a LITERAL ignore_errors: value ansible's boolean()
    # refuses (`ignore_errors: maybe`, `ignore_errors: 2`) - issue #2922.
    # Real post-validates it with the rest of the keywords before the
    # module runs, so the task fails instead of running with the value
    # silently read as "no".
    property invalid : String? = nil
    # Parent-chain fallback when this task's own templated ignore_errors:
    # resolves to omit - real keeps the inherited value instead of the
    # parse-time guess.
    property? inherited_value : Bool = false
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
    property? inherited_set : Bool = false
  end

  class CheckModeKeywords
    property? value : Bool?
    # Raw `{{ ... }}` text when check_mode: is a templated expression
    # rather than a literal boolean - same deferred-evaluation shape
    # BecomeKeywords#expr uses, and evaluated in TaskExecutor#
    # resolve_task_check_mode against live vars.
    property expr : String?
    # Parent-chain fallback when this task's own templated check_mode:
    # resolves to omit (real resets to the inherited value/default).
    property inherited_value : Bool? = nil
    property inherited_expr : String? = nil
    # Raw text of a task-level `check_mode:`/`diff:` literal that ansible's
    # boolean() post-validation refuses (issue #735: `diff: banana`,
    # `diff: 2`). Real fails the TASK with "Error processing keyword
    # 'diff': The value 'banana' could not be converted to 'bool'." at
    # keyword-validation time. Recorded here instead of raising at parse
    # time so play/block/include-apply scopes keep their lenient behavior,
    # and the executor can fail the task with the same keyword-failure
    # shape become:'s non-bool error uses.
    property invalid : String?
  end

  class DiffModeKeywords
    property? value : Bool?
    # Raw `{{ ... }}` text when diff: is a templated expression rather
    # than a literal boolean - same deferred-evaluation shape
    # CheckModeKeywords#expr uses, resolved against live vars at execution time
    # (TaskExecutor#resolve_task_diff_mode).
    property expr : String?
    # Parent-chain fallback when this task's own templated diff: resolves
    # to omit (real resets the attribute to its inherited value/default,
    # the same set_to_context path check_mode takes - issue #3292).
    property inherited_value : Bool? = nil
    property inherited_expr : String? = nil
    # See CheckModeKeywords#invalid.
    property invalid : String?
  end

  class BecomeKeywords
    property? value : Bool = false
    # Raw `{{ ... }}` text when become: is a templated expression rather
    # than a literal boolean (ansible-community.ansible-vault's own
    # `become: "{{ vault_privileged_install }}"`, defaulting false).
    # #value still holds a best-effort parse-time guess (used as
    # a fallback if this can't be rendered for some reason), but the
    # executor re-renders and overrides it at execution time, once real
    # host/role vars are available - parse time never has that context.
    property expr : String?
    # Raw text of a become: value ansible's boolean() refuses - whether the
    # task wrote it or inherited it from the play's own become: (or an
    # enclosing block/import line). Real post-validates the keyword before
    # any action plugin runs, so an unconvertible value fails every task it
    # reaches (issue #1497).
    property invalid : String? = nil
    # Whether the task wrote its own become: - a play/block/import value
    # only reaches the tasks that did not.
    property? explicit : Bool = false
    # Parent-chain fallback when a task-level templated become-family
    # keyword resolves to omit - real resets the attribute to the
    # inherited value/default on AnsibleValueOmittedError.
    property? inherited_value : Bool = false
    property inherited_expr : String? = nil
    property user : String?
    # Raw `become_flags:` keyword text (Ansible appends it to the sudo
    # become plugin's fixed argument set); templating happens at execution
    # time, like become_user's.
    property flags : String?
    # Raw `become_method:` keyword text - the become PLUGIN ansible picks
    # (default `sudo`), which decides the whole escalation command line.
    # Templated per host at execution time, like become_user's.
    property method : String?
    property inherited_user : String? = nil
    property inherited_flags : String? = nil
    property inherited_method : String? = nil
  end

  class LoopKeywords
    # Loop items already resolved at parse time (loop:, with_items:,
    # with_dict:, with_nested:, with_sequence:, with_indexed_items:).
    property items : Array(JSON::Any)?
    # True only when #items came from a literal with_items: array
    # (not loop:, which has no such behavior). Ansible's with_items:
    # implicitly applies flatten(levels=1) across ALL rendered elements -
    # `with_items: ["{{ list_a }}", "{{ list_b }}"]` where each renders to
    # its own list yields one iteration per INNER element (list_a's items
    # then list_b's items), not one iteration per outer element holding a
    # whole list as `item`. Found via nicolai86.prepare-release's own
    # `with_items: ["{{ default_directories }}", "{{ directories }}"]`.
    property? items_needs_flatten : Bool = false
    # with_fileglob patterns, resolved at execution time (needs {{ vars }}
    # substitution and filesystem access, neither available at parse time).
    property fileglob : Array(String)?
    # with_file: entries - unlike with_fileglob (a pattern to match
    # filenames), each entry names a specific file whose CONTENT becomes
    # `item` (Ansible's `file` lookup plugin). Resolved at execution
    # time for the same reasons as #fileglob (needs {{ vars }}
    # substitution and filesystem access, plus role_path for a relative
    # entry - conventionally searched under the role's own files/ dir).
    property file : Array(String)?
    # with_first_found candidate paths, resolved at execution time for the
    # same reasons as #fileglob. Unlike a glob this yields at most one
    # item - the first candidate that exists. #first_found_skip is the
    # `skip: true` form, which makes "none of them exist" a skipped task
    # rather than an error.
    property first_found : Array(String)?
    property? first_found_skip : Bool = false
    # true only for the scalar string form (`with_first_found: "{{ var }}"`
    # - parse_first_found wraps it into a one-element list, so the executor
    # couldn't otherwise tell it apart from a one-element literal list).
    # The distinction decides WHERE the undefined-ness of a reference is
    # surfaced: Ansible templates the keyword's own value strictly
    # (a scalar `{{ undefined_var }}` source fails the task), but hands a
    # literal list's candidate strings to the first_found lookup plugin,
    # which templates each term leniently - an undefined reference inside a
    # list candidate renders to nothing and just never matches a file.
    property? first_found_string_form : Bool = false
    # with_first_found:'s own paths: sub-key (as opposed to the
    # lookup('first_found', {files:, paths:})/query() function-call
    # idiom, which already threads paths: through via evaluate_first_found
    # since it goes through a raw hash, not this dedicated keyword parser).
    property first_found_paths : Array(String)?
    # loop:/with_items:/with_dict:/with_nested:/with_indexed_items: given as
    # a Jinja variable reference ("{{ some_var }}") rather than a literal
    # inline list/dict. Unresolvable at parse time since the YAML value is
    # just a scalar string until the variable context exists, so the raw
    # source keyword and template string are carried for the executor to
    # resolve at execution time (mirrors #fileglob).
    property template_kind : String?
    # Which keyword carried a LITERAL loop list (`loop:` vs `with_items:`).
    # #template_kind only marks loop sources that need templating, but
    # the executor's undefined-item Origin reporting must still land under
    # the keyword that actually holds the failing list element - ansible
    # reports `with_items:` there, not its generic `loop:` default
    # (live-verified vs 2.19.11, issue #228).
    property literal_kind : String?
    property template : String?
    # with_sequence:'s term list, resolved at execution time. The loop form
    # is a query() over the sequence lookup, so real interpolates the terms
    # and runs the plugin's argument parsing per host; carrying the list
    # (one term per YAML sequence element) lets the executor report the
    # plugin's refusals as TASK failures (issue #2804).
    property sequence_terms : Array(String)?
    # True when those terms came from the SCALAR source form. Real templates
    # a scalar source with resolve_to_container, so a template resolving to a
    # list becomes the plugin's term list; a list element resolving to a list
    # stays ONE list term (and is refused as such) - two different shapes.
    property? sequence_scalar : Bool = false
    # Set when a with_sequence term is not TEXT at all (`with_sequence: 5`
    # is a tagged int to real): the plugin's TypeError, already worded,
    # is raised at execution time.
    property sequence_type_error : String?
    # True only for the one-element-array template form, which leniently flattens
    # a scalar resolution to one item; the direct scalar form hard-fails on
    # non-list resolution (live-verified vs 2.19.12, round174 11a/11c).
    property? template_array_wrapped : Bool = false
    # with_community.general.flattened sources, kept as their raw task
    # values. Each is ordinarily a `{{ some_list_var }}` reference to a
    # list; like #fileglob/#first_found they can only be resolved at
    # execution time once the variable context exists, so the parser stores
    # them verbatim and TaskExecutor flattens the resolved lists. A literal
    # nested list term (`with_flattened: [[1,2], [3]]`) keeps its YAML
    # shape because the flattened lookup RECURSES into it - flattening the
    # serialized "[1, 2]" text instead bound two strings as loop items
    # where real iterates 1, 2, 3 (issue #2757).
    property flattened : Array(JSON::Any)?
    # Templated with_nested: sources as raw strings (literal sub-arrays as JSON):
    # factor sizes are only knowable at run time, resolved by
    # TaskExecutor#resolve_loop_nested (cf. #flattened).
    property nested_sources : Array(String)?
    # with_together: given as an array whose entries include `{{ ... }}`
    # -templated scalars (the classic `with_together: ["{{ users }}",
    # "{{ groups }}"]` shape, manala.accounts's own manala_accounts_users
    # pairing). Same defer-until-runtime design as #nested_sources
    # right above: the zip's row count is only knowable once the variable
    # context exists (a source var's real length, including zero - the
    # role defaults both to empty lists), so the raw source strings are
    # kept here and resolved + zipped by TaskExecutor#resolve_loop_together.
    property together_sources : Array(String)?
    # with_dict: given as a LIST whose elements are not all dictionaries.
    # The list is the dict lookup plugin's own terms, and a non-Mapping term
    # fails the task at runtime with that lookup's type refusal (a shaped
    # [ERROR] block only the executor can emit), so an all-dictionary list
    # resolves at parse time but this shape keeps the raw terms for
    # TaskExecutor#resolve_loop_dict_terms, like #nested_sources's
    # defer-until-runtime design.
    property dict_terms : JSON::Any?
    # with_subelements: the raw list template (usually a `{{ registered_var
    # .results }}` reference) and the subelement key. Both kept verbatim and
    # resolved at execution time once the variable context + registered vars
    # exist.
    property subelements_list : String?
    property subelements_key : String?
    # The first term when it was written as an inline list/dict literal
    # (`with_subelements: [[{name: a, sub: [x]}], sub]`). Ansible hands an
    # untemplated term to the lookup unchanged, and a list or dict is legal
    # input there - only a scalar is refused. The string form above loses
    # the container shape (safe_yaml_to_string renders it as a repr), so the
    # parsed value is kept here for the executor to iterate directly.
    property subelements_literal : JSON::Any?
    # Every lookup TERM the keyword's value supplies, in order and with its
    # YAML shape: a YAML sequence gives one term per element, any other value
    # is ONE term. Kept whole because ansible templates each term and hands
    # the list to the subelements plugin, whose own arity and type refusals
    # are the errors it reports - a source that omits the subkey must reach
    # the plugin, not fall out of the loop machinery as a non-loop run
    # (issue #2830).
    property subelements_terms : Array(JSON::Any)?
    # A non-sequence source is resolved as ONE whole template expression
    # before it becomes a term list (templar.resolve_to_container), so
    # `"{{ [parents, 'key'] }}"` is the plugin's two terms while
    # `"{{ parents }}"` is one list term and is refused. A YAML sequence is
    # never resolved that way, so its elements stay separate terms even when
    # one renders to a list.
    property? subelements_scalar : Bool = false
    # with_community.general.filetree sources - the directories to walk,
    # kept as their raw ({{ }}-unsubstituted) strings since a source is
    # ordinarily `{{ role_path }}/templates/<something>` and can only be
    # resolved at execution time once the variable context exists. See
    # FiletreeLookup for the real lookup-plugin semantics the executor's
    # resolve_loop_filetree hands these to.
    property filetree : Array(String)?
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
    property lookup_plugin : String?
    property lookup_terms : Array(JSON::Any)?
    # The keyword's value was not a YAML sequence: only then does a list the
    # term resolves to supply the lookup's terms itself.
    property? lookup_scalar : Bool = false
    # loop_control.loop_var - the variable name the loop item is exposed
    # under (Ansible default "item"). Roles like dev-sec os_hardening set
    # `loop_control: { loop_var: mount }` so an include_tasks/loop can refer
    # to `mount.path`, `mount.owner`, etc. rather than always `item`. Kept
    # verbatim and resolved at execution time; nil means the default "item".
    property var : String?
    # The deprecation tag on the loop item a looped include_tasks: loaded
    # this task from: the loop variable name and the key/index paths whose
    # values are a top-level fact's own value. propagate_include_loop_binding
    # copies the already-rendered item into Task#vars so the included task
    # can read it; without the tag riding along, a read inside the included
    # file resolved plain data and printed no INJECT_FACTS_AS_VARS block
    # (issue #3019).
    property inherited_item_fact : {String, Array(Array(String))}? = nil
    # loop_control.label - what the per-item result line shows instead of
    # the raw item, e.g. `label: "{{ item.name }}"` to keep a big dict
    # out of the output.
    property label : String?
    # loop_control.extended - exposes the `ansible_loop` dict (index,
    # first/last, allitems, nextitem/previtem, ...) for the iteration.
    property? extended : Bool = false
    # A literal loop_control.pause value, kept YAML-typed for the runtime
    # float conversion (and its conversion error). A templated value lives
    # in Task#loop_control_templates instead.
    property pause_raw : JSON::Any? = nil
  end

  # include_vars: - only set when module_name == "_include_vars".
  class IncludeVarsKeywords
    # #file is the file to load (may be templated, so it is
    # resolved at run time); #name is the optional `name:`
    # parameter, which loads the file into a single dict variable of that
    # name instead of merging its keys into the context.
    property file : String?
    property name : String?
    # The raw `hash_behaviour:` value (templated, so resolved at run time) -
    # `merge` combines the freshly loaded dict with what the variables
    # already held, anything else (including `replace`) overwrites. See
    # TaskExecutor#include_vars_apply_hash_behaviour.
    property hash_behaviour : String?
    # The task-argument key ansible-core pins its Origin on for a top-level
    # fact read inside include_vars's own path: the free-form statement's
    # `include_vars:` key, `file:` in the mapping form, `dir:` for dir mode
    # (live-verified against 2.21.6 - each names that value's own column).
    # The path is templated by the executor rather than the generic task-arg
    # finalization, so the key has to be kept from parse time.
    property origin_key : String?
    # dir:-mode parameters (Ansible's include_vars directory form,
    # the Ansible module) - #dir is
    # the (possibly templated) directory to load every vars file from;
    # #depth is the raw `depth:` string (templated, resolved
    # at run time - Ansible's depth: 0 default means UNLIMITED
    # recursion, depth: 1 means top-level files only); files_matching/
    # ignore_files/extensions/ignore_unknown_extensions mirror the
    # module's own options. The executor's execute_include_vars_dir
    # owns the details.
    property dir : String?
    property depth : String?
    property files_matching : String?
    property ignore_files : Array(String)?
    property ignore_unknown_extensions : Bool?
    property extensions : Array(String)?
    # 2.20 made a non-list `extensions:` an error ("The 'extensions'
    # option must be a list."); a bare string used to be wrapped into a
    # one-element list silently.
    property? extensions_type_error : Bool = false
    # 2.20 deprecated a bare-string `ignore_files:` (still accepted, one
    # deprecation warning per run) - removed in 2.24.
    property? ignore_files_string_deprecated : Bool = false
    # The first include_vars: argument Ansible's action-level validation
    # loop rejects ("<key> is not a valid option in include_vars"), and
    # whether a file:-style key appears beside a dir:-style key (the
    # "You are mixing file only and dir only arguments" failure). Both
    # fire at RUN time in Ansible, never at parse - see
    # execute_include_vars.
    property invalid_arg : String?
    property? mixed : Bool = false
    # Python type name of a truthy non-string include_vars file:/dir: value: the
    # plugin crashes with it before any str() copy (live-verified vs 2.21.6);
    # falsy non-strings are discarded ({nil} needle). nil for string values.
    property file_type_error : String?
    property dir_type_error : String?
  end

  # include_role: - only set when module_name == "_include_role". The
  # dynamic counterpart to a roles: list entry: resolved at execution
  # time (role name may be templated), via RoleLoader, same as roles:.
  class IncludeRoleKeywords
    property name : String?
    property vars : Hash(String, JSON::Any)?
    property dir : String?
    # tasks_from: - loads tasks/<name>.yml instead of tasks/main.yml.
    # Common in collection-shipped "shared logic" roles (e.g.
    # prometheus.prometheus's own _common role, invoked repeatedly by
    # every exporter role with a different tasks_from: per call - one
    # role directory, several distinct task-file entry points).
    property tasks_from : String?
    # vars_from: - loads vars/<name>.yml instead of vars/main.yml as the
    # role's own vars. Issue #128 found krikri parsed (and validated) the
    # key but discarded it, so a role gated on a var defined only in the
    # alt vars file failed its `when:` as undefined while Ansible passed.
    property vars_from : String?
    # defaults_from: - loads defaults/<name> instead of defaults/main.yml
    # (real's Role._load_role_yaml('defaults', main=from_files['defaults'])),
    # so the role's defaults/main.yml is not read at all. handlers_from:
    # does the same for handlers/. Issue #2566: both keys were parsed and
    # validated but never applied, so a role invoked that way ran with the
    # wrong defaults - or failed on a handler only handlers/<name> defines.
    property defaults_from : String?
    property handlers_from : String?
    # The enclosing play's `collections:` at parse time - the runtime
    # include_role search-path display carries that prefix (live-verified
    # vs 2.19.11), but the executor only has the task, not the play.
    property collections : Array(String)?
    # The play's AnsibleCollectionConfig.default_collection at parse time,
    # for the same reason: a runtime include_role:/import_role: resolves a
    # bare name inside that collection (real's IncludeRole passes its own
    # collections list, which _ensure_default_collection heads with it).
    property default_collection : String?
    # The `name:` (or `role:`) value's own line/column inside the task's
    # source - the runtime role-not-found failure's Origin block points
    # there, not at the task's first key (live-verified vs 2.19.11).
    property name_origin : {Int32, Int32}?
    # For an include_role: whose `loop:` is a literal YAML sequence, each
    # entry's own line/column. Real's looped role-not-found Origin points
    # at the failing ITEM's position, not the name: value (live-verified
    # vs 2.19.11). nil when the loop is not a literal sequence.
    property loop_item_origins : Array({Int32, Int32})?
    # An include_role:'s own boolean keyword (public/allow_duplicates/
    # rolespec_validate) whose value real cannot convert to a Python bool
    # - Ansible reports that before it resolves the role at all, as a normal
    # task failure (see RoleBoolKeywords). nil for every convertible (or
    # templated) value, and always nil for a static import_role:, where
    # the same failure is a playbook-load abort instead.
    property bool_failure : RoleBoolKeywords::Failure?
    # A DYNAMIC include_role: whose name/role: value is present but NOT a
    # string - real's IncludeRole.load only requires the KEY to exist, the
    # type check happens later in RoleInclude.load ("Invalid role
    # definition."), which for the dynamic form runs at RUN time, after the
    # task banner has printed (issue #761). Holds the raw value (as JSON)
    # so the executor can abort the run the way real's escaped exception
    # does; a static import_role:'s same value refuses the whole playbook
    # at parse time instead (see parse_include_role) and never reaches the
    # executor.
    property nonstring_name : JSON::Any?
    # The include_role: directive's own args AS WRITTEN (name/tasks_from/
    # vars_from/apply/allow_duplicates/...), unrendered. Ansible's IncludeRole
    # result carries them back out under `include_args` - but RENDERED, per
    # invocation (live-verified vs 2.19.11: `name: "{{ rn }}"` registers
    # include_args.name as the resolved role name) - so the executor renders
    # each value when it builds the registered result (issue #888).
    property args : Hash(String, JSON::Any)?
    # public:/allow_duplicates: as CONVERTED to bool at parse time (the
    # executor needs the converted value, not the raw YAML - `public:
    # "false"` and `public: 0` are private in real, which converts
    # through its bool table before deciding). nil when unwritten (the
    # role default then applies); a TEMPLATED value keeps its raw string
    # in #public_tmpl/#allow_duplicates_tmpl and is converted per host.
    property public : Bool?
    property public_tmpl : String?
    property allow_duplicates : Bool?
    property allow_duplicates_tmpl : String?
  end

  class ValidateArgumentSpecKeywords
    # Synthesized by RoleLoader when a role ships argument specs
    # (meta/argument_specs.yml/.yaml/.json, or the meta main file's
    # argument_specs: key) -
    # only set when module_name == "_validate_argument_spec". Ansible
    # auto-inserts this as the role's first task ("Validating arguments
    # against arg spec 'main' - <short_description>"); holds the entry
    # point's `options:` map (name -> {type, required, ...}) for
    # TaskExecutor#execute_validate_argument_spec to check the effective
    # vars against.
    property c_options : Hash(String, JSON::Any)?
    # True only on the role-synthesized validate_argument_spec task. Real
    # never templates that task's banner name: its `name` is built in
    # Python (Role._create_validation_task), not read from YAML, so under
    # 2.19's template-trust model it is never trusted as a template -
    # a short_description containing `{{ role_name }}` (trallnag.endlessh,
    # issue #856) or even the always-defined `{{ inventory_hostname }}`
    # banners RAW, with no `<< error >>` marker rewriting or warning. A
    # user-written validate_argument_spec task's `name:` comes from YAML
    # and templates normally, so this must only ride the synthesized one.
    property? c_auto_name : Bool = false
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
    property? c_inline : Bool = false
    # Inline-only: an `argument_spec:` written as a Jinja STRING (the
    # real-world form
    # `"{{ (lookup('ansible.builtin.file', role_path ~ '/meta/argument_specs.yml') | from_yaml).argument_specs.main.options }}"`)
    # is resolved at EXECUTION time with the task's vars context - a
    # literal dict is pre-parsed into #c_options
    # instead and this stays nil.
    property c_raw_options : String?
    # Inline-only: the Python class name Ansible's datatag layer reports
    # for an `argument_spec:` that is neither a mapping nor a string.
    # Captured at parse time because the executor cannot recover it: a
    # literal dict is pre-parsed into #c_options and
    # both an explicit YAML null and an absent key read as nil there, and
    # the name follows the VALUE's type, not its content - real 2.19.11
    # fails the task with the value's own class (live-verified: bools ride
    # untagged `<class 'bool'>`, an explicit null is `<class 'NoneType'>`,
    # ints/lists the _AnsibleTagged* subclasses, floats the same rule)
    # BEFORE any option validation runs.
    property c_non_dict_type : String?
    # Inline-only: the task's own `provided_arguments:` dict (literal
    # form). These override same-named vars in the vars context
    # (combine_vars order) and are templated at execution time.
    property c_provided : Hash(String, JSON::Any)?
    # Inline-only: a `provided_arguments:` written as a JINJA STRING,
    # kept raw for execution-time resolution (a template resolving to a
    # mapping validates normally; any other resolved type fails the
    # action plugin's dict check).
    property c_raw_provided : String?
    # Inline-only: the Python class name for a literal non-mapping
    # `provided_arguments:` (int/list/null/...). Real's action plugin
    # checks its type right after argument_spec's, before any option
    # validation (live-verified vs 2.19.11: an explicit null is
    # `<class 'NoneType'>`, ints/lists the _AnsibleTagged* subclasses).
    property c_non_dict_provided_type : String?
    # Inline-only: the task's own action args (task keywords excluded, in
    # YAML order) when the task has NO `argument_spec:` key at all. Real's
    # action plugin raises '"argument_spec" arg is required in args: <dict
    # repr>' for that shape; the executor reproduces the repr from here.
    property c_missing_args : Hash(String, JSON::Any)?
    # The play-level validate_argspec: keyword's implicit task, set on the
    # synthetic task the parser inserts at the front of the play's tasks.
    property c_context : Hash(String, JSON::Any)?
    property c_spec_file : String?
    # True only for the task PlayIterator synthesizes from a play's
    # validate_argspec: keyword: its banner is built in Python (so never
    # templated), its error repr carries a leading name key, and
    # --list-tasks/--list-tags never list it (real lists Play.tasks, before
    # the iterator builds the setup block).
    property? c_play : Bool = false
  end
end
