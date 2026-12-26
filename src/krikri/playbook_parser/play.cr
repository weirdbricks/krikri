require "../playbook_parser"

module Krikri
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
    # become: copies it (Task#become_kw.invalid) and fails when it runs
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
    # The connection: of the blocks being parsed, nil outside them.
    property block_connection : String? = nil
    # See Task#templated_keywords.
    property templated_keywords : Hash(String, String) = Hash(String, String).new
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
    # shape as Task#check_mode_kw.expr).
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
end
