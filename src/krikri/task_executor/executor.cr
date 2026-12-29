require "json"
require "colorize"
require "digest/md5"
require "digest/sha1"
require "../playbook_parser"
require "../tag_filter"
require "../variable_substitutor"
require "../plugin_manager"
require "../conditional_evaluator"
require "./result_display"
require "./handler_runner"
require "./output_routing"
require "../action_plugin_manager"
require "../inventory_parser"
require "../invocation_injection"
require "../result_shape"
require "../async_jobs"
require "../task_batcher"
require "../batch_script"
require "../ssh_manager"
require "../custom_stats"
require "../timing_profile"
require "../fact_cache"
require "../argspec_validator"
require "../python_module_runner"
require "../python_action_runner"
require "random/secure"

# The shell-plugin resolution every task's connection-time validation shares
# (executor_run_loop, executor_handlers, executor_facts_register and
# result_display all use ShellTypeSetting).
require "../shell_type_setting"

require "../facts_modules"

require "../cli_options"

require "../task_debugger"

module Krikri
  # `ansible_version` - a Ansible magic var (`{full, major, minor,
  # revision, string}`) giving the CONTROLLER's ansible-core version, used
  # by real roles for feature-detection (`ansible_version.string is
  # version_compare(min_version, '>=')`). Entirely unimplemented before -
  # any reference to it (even the common `ansible_version.string is
  # version_compare(...)` idiom, a BARE dotted lookup) resolved to this
  # engine's own "undefined" sentinel and either silently mis-evaluated
  # the comparison or (since 0.9.517's strict module-arg templating) hard
  # failed the task outright. Found live re-benchmarking xanmanning.k3s
  # (round 163 regression check) - its own `pre_checks.yml` gates on
  # exactly this pattern before doing anything else, so the WHOLE role
  # failed at task 1 on every rerun. Reports a ansible-core version
  # (not this project's own "0.9.x" version number) deliberately: this
  # engine's whole design goal is behavioral parity with Ansible, and
  # every version-gated role feature in the wild was written expecting a
  # 2.x-shaped comparison target, not a sub-1.0 one - reporting crystal's
  # own version here would make EVERY such min-version check fail
  # unconditionally, a worse outcome than picking one fixed real version.
  # 2.19.11 matches the exact ansible-core release this project's own
  # benchmark rounds compare against (see AGENTS.md/ROLES_TESTED.md).
  # Key ORDER matters, not just the values: roles that render the bare
  # dict into a debug string (`"ansible_version => {{ ansible_version }}"`,
  # buluma.os_updates' SmokeTests task) stringify it in Python dict
  # insertion order, and ansible-core builds it as
  # {string, full, major, minor, revision} - live-verified against
  # ansible-core 2.21.6. Crystal's Hash iterates in insertion order and
  # the Jinja str() path preserves it, so the literal must be written in
  # ansible's own order; a sorted-looking order makes the rendered string
  # diverge from ansible byte for byte.
  ANSIBLE_VERSION_MAGIC_VAR = JSON.parse(%({
    "string": "2.21.6", "full": "2.21.6", "major": 2, "minor": 21, "revision": 6
  }))

  # TaskExecutor - Executes tasks on hosts
  # Orchestrates task execution, variable substitution, and handler management
  class TaskExecutor
    property hosts : Array(Host)
    property tasks : Array(Task)
    property handlers : Array(Task)
    property? check_mode : Bool
    property? diff_mode : Bool
    # ansible-playbook's -v/-vv/-vvv/... count, exposed to task
    # templating as the ansible_verbosity magic var. See
    # #build_vars_context's own assignment for the full rationale.
    property verbosity : Int32
    property play_vars : Hash(String, JSON::Any)
    property? gather_facts : Bool

    # Track results for recap
    getter results : Hash(String, Hash(String, Int32))
    # Modules referenced by a task whose own when: (independent of the
    # forced-skip #when_passes? always takes for an unavailable module)
    # would have evaluated true for at least one host - i.e. genuinely
    # REACHED, not merely present somewhere in the playbook text.
    # Ansible only ever attempts module resolution for a task it's about
    # to run, so a module referenced only inside a branch that's
    # unreached on every host (`when: ansible_os_family == "Suse"` on an
    # Ubuntu run) never contributes to its exit code - the previous
    # whole-playbook static scan (PlaybookParser.unavailable_modules)
    # flagged ANY unresolvable module name found anywhere in the file
    # regardless of reachability, producing a false-positive exit 4
    # divergence from Ansible's own (often 0 or 2) exit code on
    # every such role. Found via buluma.jenkins's own zypper_repository
    # task (round 180), gated behind an OS-family branch that's false on
    # every host this project benchmarks against (Ubuntu/RHEL-family).
    getter reachable_unavailable_modules = Set(String).new
    # Track registered variables per host
    # the when: expression that last evaluated False (for register's false_condition)
    @last_false_condition : String? = nil
    # the when: LIST / merged-import clause that last raised during
    # evaluate_when_items (for decorate_conditional_value_origin's strict
    # boolean-result lineage)
    @last_failed_when_clause : String? = nil
    @registered_vars : Hash(String, Hash(String, JSON::Any))
    # Handler runner
    @handler_runner : HandlerRunner
    # True while tasks pulled in by a HANDLER's own include_tasks: run.
    # Real's callback prints every banner inside a handler flush as
    # "RUNNING HANDLER [...]" - including the tasks of a file a handler
    # include_tasks:'d and anything THEY in turn include - never
    # "TASK [...]" (live-verified vs 2.19.11). Set only around the
    # handler-include run_task_list call in #execute_handler_plugin_once
    # and restored after, so banners outside that subtree stay "TASK".
    @in_handler_flush = false
    # Facts per host
    @facts : Hash(String, Hash(String, JSON::Any))
    # The raw setup-module result per host from the most recent gather,
    # kept only for the oneline stdout callback's per-host facts line
    # (the real callback dumps the whole setup result there).
    @facts_results = Hash(String, JSON::Any).new
    # Per-host setup failures caused by a missing ansible_python_interpreter:
    # the interpreter path, whether the gather ran over SSH, and whether
    # the target's /bin/sh is dash. The Gathering Facts report prints
    # ansible's interpreter-not-found fatal block for such hosts instead
    # of the generic two-line failure.
    @facts_interpreter_missing = {} of String => {String, Bool, Bool}
    # Per-(host, interpreter) answers from remote_interpreter_probe: whether
    # an explicitly configured interpreter is absent from that target, and
    # whether its /bin/sh words the miss the way dash does. One ssh round
    # trip per pair for the play.
    @interpreter_probe_cache = {} of String => {Bool, Bool}
    # Per-connection-key discovery outcomes (issue #2680): real caches the
    # discovered interpreter per connection, so a decorated module contact
    # marks its key here and later contacts on the same connection - a
    # looped task's items, a retried attempt - never re-discover.
    @interpreter_discovery_done = Set(String).new
    # The ONE loop pass currently executing, as its own shared task-vars
    # `ansible_facts` namespace (see #begin_loop_task_vars_facts): real's
    # worker shares one task_vars dict across a loop's items (2.21's
    # TaskContext.start_loop shallow-copies _base_task_vars per item - the
    # top level keys isolate, the nested `ansible_facts` dict stays shared),
    # and the action plugin's discovery write lands in that shared dict, so
    # only the first item ever discovers. {task, namespace} - the task guards
    # the write against a nested task run (a looped include_tasks: item
    # executing its included tasks) polluting the outer loop's namespace.
    @loop_task_vars_facts : {Task, Hash(String, JSON::Any)}?
    # Per-host connection-keyword failures caught for the implicit
    # Gathering Facts task (a PlayContext post-validation error, see
    # gather_connection_password_failure): the report prints ansible's
    # two-link keyword chain for these instead of the generic failure.
    @facts_connection_keyword_failures = {} of String => ConnectionKeywordError
    # Per-host play-level `port:` values the implicit Gathering Facts task's
    # int conversion refuses, for the same report shape.
    @facts_port_failures = {} of String => String
    @facts_keyword_value_failures = {} of String => {TaskKeywordError, InheritedKeyword}
    # Hosts whose implicit gather failed on a templated no_log: that names
    # an undefined variable.
    @facts_no_log_failures = {} of String => TaskKeywordError
    # Per-host unresolvable fact-module names from the gather_facts
    # action's FACTS_MODULES resolution (issue #2898): the report prints
    # real's collapsed "The module <name> was not found in configured
    # module paths" block instead of the generic gather failure.
    @facts_modules_missing = {} of String => String
    # Per-host strict-boolean conversion failures of the implicit task's
    # ansible_facts_parallel var - the gather_facts action's own TypeError,
    # raised on the controller before any module runs (same collapsed
    # report shape as @facts_modules_missing).
    @facts_parallel_failures = {} of String => String
    # Per-host failed_modules wrapper results from the implicit gather
    # (issue #3117): the report renders real's "Action failed" chain with
    # one Sub-Event per failed fact module and the wrapper's own fatal
    # line, exactly like the explicit task path's ResultDisplay route.
    @facts_module_failure_results = {} of String => JSON::Any
    # The set_fact-produced high-precedence vars, kept apart from the
    # ordinary fact-gathering store @facts (setup/package_facts/
    # service_facts/etc).
    # Ansible ranks these very differently - "host facts" (#11 in
    # the documented precedence order) sit BELOW play vars (#12), while
    # "set_facts / registered vars" (#19) sit near the very top, above
    # task vars. merge_ansible_facts keeps a set_fact result out of @facts
    # (only a `cacheable: yes` one also lands there, because real writes
    # that through the fact cache), and writes it here instead -
    # build_vars_context/base_context_b_for use this to apply just the
    # set_fact subset at the high tier, while base_context_a_for fills the
    # rest of @facts in at the low tier. An ordinary fact-gathering module
    # (setup/package_facts/service_facts/etc) lands in @facts alone: a plain
    # `package_facts:` task's `ansible_facts.packages` was clobbering a
    # play-level `vars: packages: {...}` of the same bare name, which
    # ansible-playbook never does (a play var always wins over
    # ordinary gathered facts).
    @set_facts : Hash(String, Hash(String, JSON::Any))
    # Per-host origins (see VarOrigin) of the values @set_facts holds:
    # the set_fact mapping key's VALUE token in the set_fact task's own
    # source file - real's data lineage labels a non-boolean conditional
    # error with that position (live-verified 2.19.11: a set_fact var fed
    # to a bare `when:` reports the value's file:line:col, unlike a
    # gathered fact or registered result, which report the when: token
    # itself). Recorded at merge time; cleared wherever @set_facts is.
    @set_fact_origins : Hash(String, Hash(String, VarOrigin))
    # The "ansible_facts.*" dict form of @facts[host.name] (unprefixed
    # keys - `os_family` alongside the flat `ansible_os_family`), memoized
    # per host so build_vars_context doesn't re-walk every fact on every
    # single task - see facts_dict_for's own comment for the invalidation
    # contract this depends on.
    @facts_dict_cache = Hash(String, Hash(String, JSON::Any)).new
    # build_hostvars/build_groups are rebuilt on every #build_vars_context
    # call (once per task per host) and each rebuild walks the WHOLE
    # inventory, unlike facts_dict_for's per-host cost - quadratic in host
    # count (SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #16, measured 14x
    # at 30 hosts). Shared generation counter (not a per-host cache like
    # facts_dict_cache above, since both methods build one whole-inventory
    # result per call, not a per-host slice) bumped at every mutation site
    # of the 3 real inputs: @facts (same 3 sites facts_dict_for already
    # tracks), @registered_vars (every register: write), and @inventory
    # (meta: refresh_inventory's reload_from!). build_groups only actually
    # depends on the inventory input, but shares the same counter per the
    # item's own writeup - cheaper to keep correct than two separate ones.
    @hv_generation = 0
    @handler_dyn_generation = 0
    @hostvars_cache : Hash(String, JSON::Any)? = nil
    @hostvars_cache_generation = -1
    @groups_cache : Hash(String, JSON::Any)? = nil
    @groups_cache_generation = -1

    # An `add_host:` action mutated the shared Inventory directly (the
    # action plugin holds no executor reference), so - unlike every other
    # mutation site below - it cannot bump @hv_generation itself. Called
    # from the three ActionPluginManager.execute_action dispatch sites
    # after a successful action: without this the hostvars/groups caches
    # stay stale for the REST of the play and `hostvars['<new host>']`
    # reads "undefined" where Ansible exposes the host immediately
    # (verified live vs 2.19.11: a same-play `hostvars['dyn1']` read
    # after add_host resolves with the full magic-var entry).
    def bump_hv_generation_for_add_host(module_name : String) : Nil
      @hv_generation += 1 if module_name.in?("add_host", "ansible.builtin.add_host")
    end

    # SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #1: #build_vars_context
    # rebuilds its ENTIRE ~150-entry context from scratch on every single
    # (task, host) pair - most of that work is re-merging inputs that are
    # constant across every task run against a given host within this
    # play (@play_vars never changes after construction; host.vars never
    # mutates mid-play; @registered_vars/@included_vars/@facts change
    # only through the small set of mutation sites already audited for
    # @hv_generation above and facts_dict_for's own comment). Only
    # task.role_defaults/role_vars/task.vars and a handful of per-task
    # magic vars (role_name, connection:, ...) genuinely vary per call.
    #
    # Two per-host caches, not one, because the host-invariant inputs
    # don't sit contiguously in the real precedence order - task.vars
    # (per-task) has to land BETWEEN registered_vars and included_vars/
    # facts, not after all of them, or a real key collision would flip
    # priority (see #build_vars_context's own comment for why this
    # split exists and the exact real order it preserves). Both keyed by
    # host_name + @hv_generation, the SAME counter #build_hostvars/
    # #build_groups already use above - deliberately reused rather than
    # a separate one: it already gets bumped at every real mutation site
    # of @registered_vars/@facts (this cache's own inputs too), and one
    # more site (#execute_include_vars, the only @included_vars writer)
    # was added to cover this cache's one genuinely new input. A shared
    # counter over-invalidates slightly (an include_vars: write also
    # drops the registered_vars-only half), which is the same accepted
    # tradeoff #16's own writeup already made for build_groups.
    @base_context_a_cache = Hash(String, Hash(String, JSON::Any)).new
    @base_context_a_generation = Hash(String, Int32).new
    @base_context_b_cache = Hash(String, Hash(String, JSON::Any)).new
    @base_context_b_generation = Hash(String, Int32).new
    # Hosts that hit a failed task without ignore_errors: further tasks in
    # the play are skipped for them (Ansible's default "a failure aborts
    # the rest of the play for that host" behavior). Public - crystal-
    # play.cr reads this after #run to carry a failed host forward and
    # exclude it from every *remaining* play in the whole run too, not
    # just the rest of this one (Ansible's actual behavior; see
    # git log's `0.9.61`-found, `0.9.64`-fixed cross-cutting engine
    # gap commit).
    getter halted_hosts : Set(String)
    # Subset of halted_hosts that got there via a CLEAN meta: end_host/
    # end_play, not a real task failure. Ansible's own semantics:
    # "causes the play to end WITHOUT FAILING the host(s)" - such a host
    # must still be excluded from the REST OF THIS PLAY (the existing
    # halted_hosts mechanism already does that for free, including
    # correctly propagating out of block:/rescue:/always: nesting and
    # suppressing its own pending notified handlers - both verified
    # against ansible-playbook to behave identically to a real
    # failure for THIS play), but must NOT be treated as a failure by
    # krikri-playbook.cr's cross-play carry-forward (permanently_failed_
    # hosts) or count toward the run's overall failed/exit-code status.
    getter ended_hosts : Set(String)
    # Hosts a real failure halted in this play whose error state was
    # since cleared via meta: clear_host_errors. Ansible's own
    # documented semantics: "makes them available for targeting in
    # subsequent plays, but not continue execution in the current
    # play" - so, unlike ended_hosts, these stay in halted_hosts (the
    # current play still stops for them) but are excluded from
    # krikri-playbook.cr's cross-play carry-forward the same way.
    getter cleared_error_hosts : Set(String)
    # Hosts a handler halted while TaskExecutor#run_handlers' flush was in
    # progress, or nil outside a flush. Ansible inlines the notified
    # handlers at the flush_handlers point and runs them like ordinary
    # tasks, so a failing handler takes its host out of the play like any
    # failing task: every LATER handler of that same flush is skipped for
    # it - with and without force_handlers (live-verified vs ansible-core
    # 2.21.6, issue #2033). It lives apart from halted_hosts because
    # force_handlers still runs the handlers of a host that failed BEFORE
    # the flush, so only a halt booked DURING the flush can stop them.
    @flush_halted_hosts : Set(String)? = nil
    # What the flushes so far booked there: the play's later ones skip those
    # hosts as well.
    @handler_failed_hosts = Set(String).new
    # Hosts halted by a task failure whose block still owed a rescue:/
    # always: chain at that moment (see @block_chain_depth). Ansible
    # books a failure into _tqm._failed_hosts - the population its
    # max_fail_percentage: threshold is measured against - only when the
    # failure leaves the host with nothing left to run
    # (_process_pending_results: `is_failed and state.run_state ==
    # COMPLETE`); a mid-chain failure lands the host in RESCUE/ALWAYS
    # instead and is NEVER booked, so it must not count toward the
    # threshold even after the block's end re-halts the host. Verified
    # against ansible-core 2.21.6: a failing block task with more body
    # tasks to come never trips max_fail_percentage: at all - the body's
    # later tasks (on the healthy hosts), the always: section and all
    # later tasks still run.
    @chain_pending_failures : Set(String) = Set(String).new
    # Nesting depth of block body/rescue sections that still owe a
    # rescue:/always: chain. A failure booking a halt while this is > 0
    # is recorded in @chain_pending_failures instead of counting toward
    # max_fail_percentage: (see above).
    @block_chain_depth : Int32 = 0
    # Hosts a `meta: end_role` ended the calling role for, keyed by the
    # role's own filesystem root (task.role_path - the identity two tasks
    # of the same role invocation share). Every remaining task of that
    # role is silently skipped for such a host - Ansible consumes
    # them in the iterator without banners or recap counters, and does
    # NOT touch the parent role, depended-on roles or later
    # include_role: calls of the same role.
    @role_ended_hosts : Hash(String, Set(String))
    # Run-time, per-host dependency dedup tally (issue #320). krikri used
    # to collapse a reached-again meta/main.yml dependency entirely at
    # load time, but real ansible defers the decision to EXECUTION, per
    # host: the role identity is skipped only once an EARLIER identical
    # occurrence actually completed a non-skipped task for that host -
    # real's strategy sets role._had_task_run on ok/changed/failed results
    # only, never on a skip, so a shared dependency whose every task was
    # skipped (e.g. `{ role: c, when: ansible_distribution == 'MacOSX' }`
    # on a Linux host) still prints its own full `skipping:` block on
    # every later reach. Holds, per host name, {role_dedup_key =>
    # occurrence id that first ran it}: the owner occurrence's tasks keep
    # running, and a task tagged with the same key but a different
    # occurrence id is silently skipped - no banner, no `skipping:` line
    # and no recap entry, exactly like real's silent iterator consume.
    # Hosts run in concurrent fibers (--forks worker pool), so reads and
    # writes go through a mutex.
    @ran_dep_role_occurrences : Hash(String, Hash(String, Int64)) = Hash(String, Hash(String, Int64)).new
    @ran_dep_role_occurrences_mutex = Mutex.new
    # Full inventory, used to resolve delegate_to: targets that aren't
    # necessarily in this play's own host list (e.g. "localhost" when the
    # play targets a remote group). Optional - a caller that doesn't pass
    # one (or a delegate_to: target it can't find) falls back to a bare
    # Host constructed from the target name, same as Inventory#get_hosts's
    # own implicit-localhost behavior.
    @inventory : Inventory?
    # Path/script the current @inventory was parsed from - needed only by
    # meta: refresh_inventory, to know what to re-parse. Optional the
    # same way @inventory is: the `ansible` ad-hoc CLI's own TaskExecutor
    # never passes one (a single synthetic task, no plays to refresh
    # between), so refresh_inventory there is a documented no-op rather
    # than a crash.
    @inventory_path : String?
    # Every inventory source @inventory was merged FROM (repeated -i). Only
    # populated by krikri-playbook, and only consulted when there is more
    # than one: meta: refresh_inventory has to re-merge them all, not just
    # re-parse @inventory_path (which holds the single source otherwise).
    @inventory_sources : Array(String)?
    # Batches consecutive independent tasks bound for the same remote
    # host into a single SSH round trip instead of one round trip per
    # task - default on since 0.9.63; --no-batching opts out. See
    # TaskBatcher for the batchability predicate and git log's
    # `0.9.61`/`0.9.62`/`0.9.63` commits for the design, hardening pass,
    # and the correctness/timing verification behind the default flip.
    @batching_enabled : Bool
    # Maps a task to the full group (including itself) TaskBatcher.plan
    # assigned it to - only populated for groups of size >= 2 (a size-1
    # "group" behaves identically to no entry at all: the normal
    # one-task-at-a-time path). Computed lazily per flat task list
    # (a play's top-level tasks, or one block's nested list) the first
    # time that list is iterated - see `ensure_grouped`.
    @task_group : Hash(Task, Array(Task))
    # Which flat task lists (by Array#object_id) have already been
    # planned, so `ensure_grouped` doesn't replan a block's own list on
    # every visit (loops, multiple hosts, etc.) - purely a memoization
    # concern, not a correctness one; replanning would just recompute the
    # exact same groups.
    @grouped_lists : Set(UInt64)
    # {host name, group object_id} for every batch group already executed
    # on that host. Separate from @batch_cache so cache entries can be
    # evicted as they are consumed without a later group member mistaking
    # the empty cache for "not yet run" - see try_batched_result.
    @batch_groups_run : Set({String, UInt64})
    # Variables loaded by include_vars:, per host. Kept separate from
    # @facts so they don't leak into the `ansible_facts` dict, and applied
    # after VariableContext.build but before facts, so a set_fact: still
    # wins - matching include_vars sitting below set_fact in
    # Ansible's precedence ladder.
    @included_vars : Hash(String, Hash(String, JSON::Any))
    # Origins for include_vars:-loaded keys, per host (see VarOrigin):
    # real points a name-template error inside such a value at the
    # INCLUDED FILE's own value position. Filled next to every
    # @included_vars store site; an entry is only ever consulted for a
    # key @included_vars actually holds.
    @included_var_origins : Hash(String, Hash(String, VarOrigin))
    # Per host, per task: the result already fetched via a batch's single
    # SSH round trip (nil = that task's when: was false, already handled
    # - see `execute_batch_group`), consumed lazily as the task-major
    # loop naturally reaches each task, exactly where it would have
    # called execute_task_once for it otherwise. This is what lets
    # register:/notify:/changed_when:/stats/halt bookkeeping stay
    # completely unmodified by batching - only the transport that fills
    # this cache changes.
    #
    # Each entry also carries the vars_context that was built to prepare
    # that task's batch step, so `execute_task` can reuse it instead of
    # calling build_vars_context again when it reaches the same task -
    # otherwise every batched task pays for that construction twice.
    @batch_cache : Hash(String, Hash(Task, {JSON::Any?, Hash(String, JSON::Any)}))
    # Warnings and deprecations captured during batch-build's up-front
    # when: evaluation and step preparation, per (host, task): real only
    # prints them when the task is actually reached (issue #489 - a later
    # member's jinja-constant warning surfaced during batch-build, ahead of
    # earlier members' output and even for tasks an earlier member's
    # failure keeps the play from ever reaching; issue #979 for the
    # INJECT_FACTS_AS_VARS/play_hosts read deprecations a never-reached
    # member's when: or template raised there), so the captured output
    # rides here and is emitted by try_batched_result exactly when the task
    # is consumed; leftovers for never-reached tasks are never printed, and
    # a held-back deprecation only claims its dedupe key if it prints.
    @batch_captured_warnings : Hash(String, Hash(Task, ResultDisplay::CapturedStderr))
    # The eager pre-upload probe's already-evaluated `when:` verdicts for
    # the CURRENT task's deferred hosts, keyed by host name (issue #1745:
    # re-evaluating the clause ran a side-effectful lookup twice and
    # printed its warning class ahead of the task banner).
    # @probe_verdict_task guards the map so a leftover from an earlier
    # task (or the same Task object reused by a handler) is never
    # applied to a different pass; run_task_batch clears both per task.
    @probe_when_verdicts : Hash(String, ProbeWhenVerdict)
    @probe_verdict_task : Task?
    # Readings a DYNAMIC include statement's own templating raised - its
    # `when:` clause, then its path - kept per host from the moment the
    # statement starts judging that host until the statement either LOADS
    # (dropped: real attaches them to the include task's result, and the
    # strategy's "included:" display never shows a result's warnings,
    # issue #1187) or FAILS (shown ahead of the failure text, where that
    # same result's warnings DO display: a role that resolves nowhere, a
    # missing tasks file, an unconvertible keyword - live-verified against
    # 2.21.6, issue #2352). One holder for every include statement, so the
    # `when:` and path readings replay together in read order from every
    # failure display point (see hold/replay/drop_include_statement_readings
    # in executor_blocks_includes.cr).
    @include_statement_readings = {} of String => Array(Proc(Nil))
    # Max hosts run concurrently per task via the --forks flag; defaults
    # to 5, matching ansible-playbook's own default (--forks 1
    # restores the original one-host-at-a-time behavior). Only tasks
    # `task_forkable?` allows actually fan out - run_once:/block:/
    # include_role: (and a non-looped include_tasks:, batched by its own
    # execute_include_tasks_multi path instead) always run one host at a
    # time regardless of this value. A *looped* include_tasks: IS
    # forkable. See `run_task_for_hosts_in_parallel`.
    @forks : Int32
    # True for the `ansible` ad-hoc CLI (as opposed to `krikri-playbook`
    # running a playbook): suppresses the playbook-style "TASK [...]"
    # banner (ad-hoc has no task name to show - it's always exactly one
    # synthetic task) and switches finish_single_task's result display
    # to ResultDisplay.display_adhoc_result, matching Ansible's own
    # `host | SUCCESS => {...}` minimal-callback output instead of
    # ansible-playbook's `ok: [host]`.
    @adhoc : Bool
    # SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #22: one persistent
    # worker fiber per host, created lazily on first need, lives for
    # the executor's lifetime. Each worker loops receiving
    # `WorkMessage`s (task + host + per-call results/done_signal/gate),
    # executes the task against that host, writes the result, and
    # signals done. Eliminates the spawn-per-task fiber churn the old
    # `run_task_for_hosts_in_parallel` / `gather_facts_for_all_hosts`
    # patterns paid: 100 hosts x 100 tasks used to be 10,000 spawn/destroy
    # cycles, now one spawn per host (100 total).
    #
    # No explicit cleanup: workers loop on `receive` for the executor's
    # lifetime and are killed when the process exits. Crystal's runtime
    # reaps them. Safe here because krikri-playbook is a CLI tool (one
    # process per play invocation) - if it ever becomes a long-running
    # server, this would need explicit shutdown signaling.
    @host_worker_pool : Hash(String, Channel(WorkMessage)) = {} of String => Channel(WorkMessage)

    # run_once: per-task election of the one host that actually executes
    # it (keyed by Task object - a Task shared across hosts is the same
    # reference). The first host to reach execute_task for the task wins;
    # every other host copies the winner's registered value instead of
    # executing. Elected on arrival rather than pinned to @hosts.first so
    # an unreachable/halted first host doesn't leave the task unexecuted.
    # Linear-only: free/host_pinned never elects, running the task on
    # every host (issue #2459).
    @run_once_elected : Hash(Task, String) = {} of Task => String

    # SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #22: message payload
    # sent through each host's persistent worker channel. A class (not
    # a record) because the worker mutates state via the shared
    # `results` and `done_signal` references - both are reference types,
    # so even though the message itself is passed by value through the
    # Channel, the inner references are shared with the dispatcher's
    # own copies, which is exactly the sync we want.
    private class WorkMessage
      getter task : Task
      getter host : Host
      getter results : Hash(String, IO::Memory)
      # Carries the FINISHED host's name, not just a tick: the caller
      # prints each host's buffer as its name arrives, which is what
      # gives Ansible's completion-order output.
      getter done_signal : Channel(String)
      getter gate : Channel(Nil)

      def initialize(@task : Task, @host : Host, @results : Hash(String, IO::Memory), @done_signal : Channel(String), @gate : Channel(Nil))
      end
    end

    def initialize(
      @hosts,
      @tasks,
      @handlers = [] of Task,
      @check_mode = false,
      @diff_mode = false,
      @verbosity = 0,
      @play_vars = {} of String => JSON::Any,
      # Play#all_role_defaults / #all_role_vars - every static role's own
      # defaults/vars, visible to EVERY role in the play including ones
      # that ran earlier (Ansible loads them all at play setup).
      # See #build_vars_context for exactly where they rank.
      @all_role_defaults = {} of String => JSON::Any,
      @all_role_vars = {} of String => JSON::Any,
      # A dynamic include_role: with public: true publishes its role's
      # (and its dependencies') vars/defaults play-wide from that
      # point on - the executor merges these layers alongside the
      # static ones (real's VariableManager reads play.roles, which the
      # include appended its role to).
      @dyn_public_defaults = {} of String => JSON::Any,
      @dyn_public_vars = {} of String => JSON::Any,
      @dyn_public_default_origins = {} of String => VarOrigin,
      @dyn_public_var_origins = {} of String => VarOrigin,
      # Origins for the play vars and the play-wide role layers (see
      # VarOrigin) - consumed only by the task-name template-error
      # warning, riding alongside the value hashes they mirror.
      @play_var_origins = {} of String => VarOrigin,
      @all_role_default_origins = {} of String => VarOrigin,
      @all_role_var_origins = {} of String => VarOrigin,
      @gather_facts = true,
      @inventory = nil,
      @inventory_path = nil,
      @inventory_sources = nil,
      @batching_enabled = true,
      @forks = 5,
      @smart_gathering = false,
      fact_store : Hash(String, Hash(String, JSON::Any))? = nil,
      # Run-scoped store for `set_fact:`-produced high-tier vars.
      # Ansible ranks set_facts near the very top of the precedence ladder
      # and keeps them for the WHOLE RUN - a play-2 play var must not
      # shadow a play-1 set_fact (verified against ansible-core
      # 2.19: a two-play repro prints play 1's set_fact value in play 2
      # even though play 2 declares a same-named vars: entry). This used
      # to be per-play unconditionally, so exactly that shadowing
      # happened whenever plays re-declared the var. The caller passes
      # the same store to every play's executor; per-play isolation
      # remains the default when nil (specs, ad-hoc use).
      set_fact_store : Hash(String, Hash(String, JSON::Any))? = nil,
      # Run-scoped store for `register:` results. Ansible keeps a
      # registered result on the host for the WHOLE RUN - play 2 can read
      # play 1's registered var directly and through hostvars[<host>]
      # (verified against ansible-core 2.19.11). The caller passes the
      # same store to every play's executor; per-play isolation remains
      # the default when nil (specs, ad-hoc use).
      registered_store : Hash(String, Hash(String, JSON::Any))? = nil,
      included_vars_store : Hash(String, Hash(String, JSON::Any))? = nil,
      included_var_origins_store : Hash(String, Hash(String, VarOrigin))? = nil,
      @adhoc = false,
      # -e/--extra-vars. Ansible's HIGHEST-precedence scope: they
      # beat play vars, role vars, task vars, inventory and facts, and
      # (verified against ansible-core 2.19.4) a later `set_fact` cannot
      # override one either - which is why these are applied at the very
      # END of build_vars_context rather than as a base layer.
      @extra_vars = {} of String => JSON::Any,
      # Origins for extra-var VALUES that came from `-e @file` (see
      # VarOrigin): a name-template error inside one reports the FILE's
      # own value position (live-verified vs 2.19.11), not
      # "<CLI option '-e'>". k=v / inline-JSON extra vars have no
      # entry here and keep the CLI-option origin.
      @extra_var_origins = {} of String => VarOrigin,
      # --force-handlers / the `force_handlers: true` play keyword: run
      # notified handlers even for a host a task already failed on.
      @force_handlers = false,
      # `vars_files:` - candidate path lists, resolved per host because a
      # path may be templated against that host's own facts.
      @vars_files = [] of Array(String),
      @vars_files_dir = ".",
      # The playbook's own directory, absolute - Ansible's
      # `playbook_dir` magic var (see #apply_path_magic_vars). Defaults
      # to the working directory, which is also what Ansible
      # reports for an ad-hoc run with no playbook at all.
      @playbook_dir = ".",
      # The entry playbook's directory (the loader's parse-time basedir),
      # used for collection/module/plugin SOURCE resolution. #playbook_dir
      # follows the defining file of each imported play (real's per-play
      # loader basedir), but real resolves a collection module through the
      # collection loader the FQCN import registered, so source lookup must
      # stay anchored at the entry playbook's tree (issue #2855).
      @entry_playbook_dir : String? = nil,
      # See Play#any_errors_fatal / Play#max_fail_percentage.
      @any_errors_fatal = false,
      @max_fail_percentage : Float64? = nil,
      # Hosts the pre-upload pass already found unreachable. Rather than
      # dropping them from the play, each task on such a host yields an
      # unreachable result - which is what makes per-task
      # `ignore_unreachable:` possible at all.
      @unreachable_hosts = Set(String).new,
      # Every host the PLAY named, not only this serial batch. Real's
      # strategy keeps `_hosts_cache` for the whole play and a run_once
      # task's pending fact layers fan out over it (get_task_hosts), so a
      # run_once in an early serial batch writes the cache entries of
      # hosts that have not run yet (issue #2841). nil = the batch, the
      # behavior every spec and ad-hoc caller keeps.
      @play_hosts : Array(Host)? = nil,
      # The SSH transport's own error detail per host in
      # @unreachable_hosts that the pre-upload pass discovered
      # (PluginManager.batch_upload_plugins_for_playbook's return value).
      # The task-level UNREACHABLE! reports embed it in the fatal msg the
      # way ansible-playbook embeds the transport error ("Failed to
      # connect to the host via ssh: ssh: connect to host ...: ...");
      # hosts unreachable for other reasons fall back to the connection
      # host as before.
      @unreachable_ssh_errors = {} of String => String,
      # `strategy:` - see Play#strategy. Only "free" changes anything
      # here; linear is this engine's existing behavior, and
      # host_pinned is treated as free (its only difference is worker
      # affinity, which this engine has no equivalent of).
      @strategy : String? = nil,
      # See Play#ignored_strategy_plugin / StrategyRetryFallback: the
      # attempts and gap a task falls back to when THIS play's third-party
      # strategy plugin had to be ignored and the task wrote neither
      # `until:` nor `retries:`. Zero retries (the default) means the
      # fallback is off, which is the whole-run behaviour for every play
      # whose strategy this engine implements (issue #1542).
      @strategy_retry_fallback : Int32 = 0,
      @strategy_retry_delay : Float64 = 5.0,
      # See Play#gather_subset - forwarded to the facts plugin, which
      # does the actual family filtering.
      @gather_subset = [] of String,
      # See Play#gather_timeout / Play#fact_path - the other two play
      # keywords Ansible feeds its implicit setup call.
      @gather_timeout : Int64? = nil,
      @fact_path : String? = nil,
      # See Play#remote_user.
      @remote_user : String? = nil,
      # See Play#connection - the play's default connection plugin; only
      # applies where no ansible_connection var does, since Ansible's
      # vars outrank the play keyword (unlike the task keyword, which
      # this engine keeps unconditional).
      @connection : String? = nil,
      # The play's `become:` keyword - the become flag the play's implicit
      # Gathering Facts task inherits (real's implicit setup task is a real
      # task carrying the play's become settings, so its become-plugin
      # resolution - and its ansible_become_method var check - run there
      # too; issue #395).
      @play_become : Bool = false,
      # The play's own unconvertible become: value, if it wrote one (see
      # Play#become_invalid). The implicit Gathering Facts task inherits
      # it too and real's PlayContext post-validation fails that task with
      # the keyword conversion error (issue #1497).
      @play_become_invalid : String? = nil,
      # The play's become: value token - the Origin real labels that
      # Gathering Facts failure's lower chain links with.
      @play_become_origin : {String, Int32, Int32}? = nil,
      # The play's become-family keywords - the implicit Gathering Facts
      # task is a real task inheriting them, so its setup module runs as
      # the become user (with the play's flags/method) like any other task.
      @play_become_user : String? = nil,
      @play_become_flags : String? = nil,
      @play_become_method : String? = nil,
      @play_become_keyword_origins = Hash(String, {String, Int32, Int32}).new,
      # See Play#debugger.
      @debugger : String? = nil,
      # See Play#invalid_keywords: the implicit Gathering Facts task
      # inherits the play's own values and fails on them like any task.
      @play_invalid_keywords = Hash(String, InheritedKeyword).new,
      # See Play#no_log_scope - the implicit Gathering Facts task inherits
      # the play's no_log like any task (issue #2970).
      @play_no_log_scope : NoLogScope? = nil,
      # The playbook FILE path (not just #playbook_dir) - Ansible's
      # task-arg templating failures embed the offending task's source
      # location from the playbook YAML (see
      # #finalize_args_failure_message). nil (specs, ad-hoc) omits that
      # context block.
      @playbook_file : String? = nil,
      # The play's own source position - Ansible labels the implicit
      # Gathering Facts task's `task path:` line with the play's location
      # (see Play#source_file/#source_line).
      @play_source_file : String? = nil,
      @play_source_line : Int32 = 0,
      # See Play#throttle_value - the cap the implicit Gathering Facts
      # task inherits, and whose dispatch-time conversion real performs
      # (see ThrottleValue).
      @play_throttle_value : ThrottleValue = ThrottleValue::ABSENT,
      # See Play#ignore_unreachable - an inherited FieldAttribute in
      # ansible, so the implicit Gathering Facts task carries it too and
      # an ignored unreachable there leaves the host in the play
      # (issue #1680).
      @play_ignore_unreachable : Bool = false,
      # See Play#port - the implicit Gathering Facts task carries the play's
      # port keyword too (real's setup task is a real task inheriting the
      # play's field attribute), and an unconvertible value fails the gather
      # before any fact is collected.
      @play_port : Int32? = nil,
      @play_port_expr : String? = nil,
      @play_port_invalid : String? = nil,
      @play_port_origin : {String, Int32, Int32}? = nil,
      # The synthetic implicit Gathering Facts task the play-level
      # port: render memoizes on (issue #3296 leftover); see
      # gather_play_port_resolution.
      @gather_port_task : Task? = nil,
    )
      # A retry loop cannot share an SSH round trip with anything: its
      # attempts are sequential by nature. With the ignored-strategy
      # fallback on, EVERY task of this play may be retried, so batching
      # is off for the play (issue #1542); a task that wrote its own
      # retries:/until: is excluded from batching per task instead.
      @batching_enabled = false if @strategy_retry_fallback > 0
      @results = Hash(String, Hash(String, Int32)).new
      # The caller owns run-scoped stores and hands the same ones to every
      # play's executor, so facts (and set_facts/registered vars) from
      # play 1 are still there in play 4 - Ansible keeps them in
      # memory for the whole run, cache or not. With no store passed (the
      # default), this is per-play exactly as before (specs, ad-hoc use).
      @facts = fact_store || Hash(String, Hash(String, JSON::Any)).new
      @set_facts = set_fact_store || Hash(String, Hash(String, JSON::Any)).new
      @set_fact_origins = Hash(String, Hash(String, VarOrigin)).new
      # Registered vars share the run the same way (Ansible keeps a
      # register: result visible to every later play, directly and via
      # hostvars).
      @registered_vars = registered_store || Hash(String, Hash(String, JSON::Any)).new
      @included_vars = included_vars_store || Hash(String, Hash(String, JSON::Any)).new
      @included_var_origins = included_var_origins_store || Hash(String, Hash(String, VarOrigin)).new
      @halted_hosts = Set(String).new
      # A looped include_tasks' [ERROR] conditional chain prints once per
      # (task, host) - at the FIRST failing item, not once per item
      # (issue #627).
      @item_when_chain_emitted = Set({UInt64, String}).new

      # The failing task + result per host, for `rescue:`'s ansible_failed_task /
      # ansible_failed_result vars (real exposes both inside rescue and always
      # only after a block failure; cleared when the rescue finishes).
      @failed_task_info = Hash(String, {Task, JSON::Any}).new
      # Real's include-load failures are booked by the strategy itself
      # (linear.py increments 'failures' and calls mark_host_failed), not
      # through a task result's normal failure branch - so a surrounding
      # block's rescue: runs but the count is NEVER moved into 'rescued'
      # (recap failed=1 rescued=0, live-verified vs 2.21.6). This counter
      # lets the block paths exclude those failures from their own
      # failed->rescued conversion.
      @strategy_include_failures = Hash(String, Int32).new(0)
      @failure_vars = Hash(String, Hash(String, JSON::Any)).new
      @ended_hosts = Set(String).new
      @cleared_error_hosts = Set(String).new
      @role_ended_hosts = Hash(String, Set(String)).new
      # The hosts each meta: task has already printed its TASK banner for
      # - real's linear strategy sends that callback once per host for the
      # actions it does not treat as run_once (issue #2633).
      @meta_banner_hosts = Hash(Task, Set(String)).new
      # The run_once-shaped meta: actions real dispatches for the play's
      # first host only.
      @meta_once_dispatched = Set(Task).new
      # Set while a meta: flush_handlers task's host loop is dispatching it
      # (see TaskExecutor#run_task_batch) and raised by the flush branch so
      # the handlers run once every host has been dispatched, like real.
      @meta_flush_deferred = false
      @meta_flush_pending = false
      @task_group = Hash(Task, Array(Task)).new
      @grouped_lists = Set(UInt64).new
      @batch_cache = Hash(String, Hash(Task, {JSON::Any?, Hash(String, JSON::Any)})).new
      @batch_captured_warnings = Hash(String, Hash(Task, ResultDisplay::CapturedStderr)).new
      @probe_when_verdicts = Hash(String, ProbeWhenVerdict).new
      @probe_verdict_task = nil
      @batch_groups_run = Set({String, UInt64}).new

      @hosts.each do |host|
        @results[host.name] = {
          "ok"          => 0,
          "changed"     => 0,
          "unreachable" => 0,
          "failed"      => 0,
          "skipped"     => 0,
          "rescued"     => 0,
          "ignored"     => 0,
        }
        @registered_vars[host.name] ||= {} of String => JSON::Any
        # ||=, not =: a shared run-scoped store may already hold this
        # host's facts from an earlier play, and pre-seeding must not
        # wipe them. Registered vars carry across plays the same way.
        @facts[host.name] ||= {} of String => JSON::Any
        # ||= for set_facts too - same reasoning, same run scope (Ansible keeps a play-1 set_fact above play vars in play 2).
        @set_facts[host.name] ||= {} of String => JSON::Any
        @set_fact_origins[host.name] ||= {} of String => VarOrigin
      end

      # Ansible's VariableManager merges the configured fact cache into
      # every host's vars on every play, gathering mode regardless - a
      # play with `gather_facts: false` still sees what an earlier RUN
      # cached (live-verified vs 2.21.6). Seed only hosts with nothing
      # in the run-scoped store: facts gathered or set_fact'ed by an
      # earlier play of this same run outrank the older cache.
      if FactCache.enabled?
        @hosts.each do |host|
          next unless @facts[host.name].empty?
          next unless cached = FactCache.read(host.name)
          @facts[host.name] = cached
          @facts_dict_cache.delete(host.name)
          @hv_generation += 1
        end
      end

      # See flatten_handler_blocks's own comment: a block:-wrapped
      # handler (handlers/main.yml entries using block:/rescue: purely
      # to add rescue-time diagnostics around the real handler) must be
      # expanded into its nested block_tasks BEFORE HandlerRunner ever
      # sees @handlers - every downstream handler lookup/dispatch path
      # only ever understands a flat Array(Task).
      @handlers = flatten_handler_blocks(@handlers)

      # Initialize handler runner
      @handler_runner = HandlerRunner.new(@handlers, @hosts)
      @handler_runner.no_log_resolver = ->(handler : Task, host : Host) : Bool {
        resolve_task_no_log(handler, build_vars_context(handler, host))
      }
      # Real's free strategy dequeues handler tasks through the same loop
      # that refuses BYPASS_HOST_LOOP actions, so a pause:/add_host:
      # handler aborts the run exactly like a regular task does - before
      # its RUNNING HANDLER banner (live-verified vs ansible-core 2.21.6,
      # issue #1810). The check itself is a no-op outside free/host_pinned.
      # run_once: is refused there too and the handler runs on every host
      # (issue #2459), with the same once-per-run warning a task gets.
      @handler_runner.pre_execute_check = ->(handler : Task) do
        check_free_strategy_bypass_host_loop!(handler)
        warn_free_strategy_run_once(handler)
      end
      # Linear's handler loop runs a BYPASS_HOST_LOOP action (pause,
      # add_host) or an explicit run_once: handler on the first host that
      # would execute it; free/host_pinned refuses the former and warns
      # then runs the latter on every host.
      @handler_runner.bypass_host_loop_elected = ->(handler : Task) : Bool {
        !free_strategy? && bypass_host_loop_elected?(handler)
      }
      @handler_runner.handler_run_once_completed = ->(handler : Task, host : Host) : Nil {
        handler_run_once_finished(handler, host)
      }
      @handler_runner.handler_scope_begin = -> {
        begin_handler_scope
      }
      @handler_runner.handler_scope_end = -> {
        finish_handler_scope
      }
    end

    # The directory module/collection/plugin SOURCE files resolve against:
    # the entry playbook's tree, never an imported play's own directory
    # (see @entry_playbook_dir).
    private def source_root : String
      @entry_playbook_dir || @playbook_dir
    end

    # Main execution loop
    def run : Nil
      # Gather facts if enabled
      if @gather_facts
        gather_facts_for_all_hosts
      end

      # Real flushes the handlers after every section, an empty one too. The
      # lists are kept for the whole play: ensure_grouped tells them apart by
      # their object_id.
      sections = Task::Section.values.map { |section| @tasks.select(&.section.==(section)) }
      sections.each do |tasks|
        if free_strategy?
          run_free(tasks)
        else
          run_task_batch(tasks, @hosts)
          # A play that ends over a failure runs no handlers.
          abort_play?(@hosts)
        end
        run_handlers
      end

      # Ansible's linear strategy re-checks the max_fail_percentage:
      # threshold after EVERY result batch, so a failure in the play's
      # LAST task - or in a handler, which no run_task_batch iteration
      # follows - still ends the play with its banner, right after the
      # fatal and before the recap (live-verified vs ansible-core 2.21.6,
      # issue #1534). Without this the between-tasks check never gets
      # another chance to run.
      abort_play?(@hosts) unless free_strategy?
    end

    # One host's whole task list, flushing output after EACH task rather
    # than at the end. Ansible emits a host's banner and its result
    # together - under `free` you see "TASK [x] / changed: [h2]" as a
    # pair, then h2's next pair, while h1 is still working - so buffering
    # per host (rather than per task) would group all of a host's output
    # into one block and lose exactly the interleaving the strategy is
    # for.
  end
end
