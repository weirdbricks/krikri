require "./playbook_parser"
require "./action_plugin_manager"
require "./plugin_manager"
require "./connection_settings"

module Krikri
  # Pure planning logic for task batching (on by default; --no-batching
  # disables it) - groups a flat
  # task list into consecutive "batchable runs" with no I/O, no
  # host/vars dependency, and no knowledge of connection type.
  # TaskExecutor decides separately
  # (per host, at run time) whether a given run of size >= 1 is actually
  # worth/eligible for a real batched SSH round trip; a size-1 run here
  # just means "this task can't extend a run on either side" and behaves
  # exactly like today's one-task-at-a-time path.
  #
  # A task can only safely share a batch with its neighbors if nothing
  # about executing it needs data that only exists once an earlier task
  # in the SAME run has actually executed remotely - see the reasoning
  # behind each condition below.
  module TaskBatcher
    # Groups *tasks* (one flat list - a play's top-level tasks, or one
    # block:/rescue:/always:'s own nested list; this does not recurse
    # into block_tasks/rescue_tasks/always_tasks itself - call it
    # separately for each nested list you also want grouped) into
    # consecutive runs, preserving order. Every task in *tasks* appears
    # in exactly one returned group.
    # *aborts_on_notify* (supplied by TaskExecutor, which owns the play's
    # handler list) answers "if this task fires its notify:, will the run
    # abort with HandlerNotFoundError?" - Ansible stops right there,
    # having run nothing after it, while a batch group would already have
    # executed every remaining step in the same SSH round trip, applying
    # real side effects on the target that Ansible never applies.
    # Such a task therefore ENDS its group (it may still run batched with
    # what precedes it - the abort happens after it, not before). Only a
    # notify: that is CERTAIN to abort breaks the run, so an ordinary
    # playbook loses no batching at all.
    def self.plan(tasks : Array(Task), aborts_on_notify : Proc(Task, Bool)? = nil) : Array(Array(Task))
      groups = [] of Array(Task)
      current = [] of Task
      # Compiled once per register name, when it's added below - not
      # once per (task, name) pair inside references_register?, which
      # used to recompile the same pattern for every later task in the
      # run that needed checking against it.
      seen_registers = Hash(String, Regex).new

      flush = -> {
        groups << current unless current.empty?
        current = [] of Task
        seen_registers = Hash(String, Regex).new
      }

      tasks.each do |task|
        if breaks_run?(task, group_has_registers: !seen_registers.empty?)
          flush.call
          groups << [task]
          next
        end

        flush.call if references_register?(task, seen_registers)

        # A dedup-tagged task (a meta/main.yml dependency occurrence's
        # stream, issue #320) may only share a batch run with tasks of the
        # SAME occurrence: the executor's per-host tally decides an
        # occurrence's tasks AFTER the earlier occurrence has completed -
        # and a batch script pre-executes every member of its run in one
        # SSH round trip, so a group spanning occurrence boundaries would
        # run a silently-skipped re-occurrence's module against the real
        # target (real side effects) before the tally could veto it.
        # Occurrence boundaries are also identity boundaries between
        # otherwise-adjacent task streams, so splitting here costs nothing
        # that a register-reference split wouldn't already cost.
        if !current.empty? && occurrence_identity(current.first) != occurrence_identity(task)
          flush.call
        end

        current << task

        if aborts_on_notify && aborts_on_notify.call(task)
          flush.call
          next
        end

        if (reg = task.register) && !reg.empty?
          seen_registers[reg] = /\b#{Regex.escape(reg)}\b/
        end
      end

      flush.call
      groups
    end

    # The (dedup key, occurrence id) pair identifying which dependency
    # invocation's task stream a task belongs to (nil/nil for everything
    # untagged) - see the occurrence-boundary split in #plan.
    private def self.occurrence_identity(task : Task) : {String?, Int64?}
      {task.role_dedup_key, task.role_occurrence_id}
    end

    # A task in any of these categories can never extend (or be extended
    # by) a batch run - it's always its own length-1 group (the one
    # exception: a template: joining a register-free group, see
    # runs_as_action_plugin? below):
    #
    # - block?/include_tasks?/include_role?: structural/dynamic, handled
    #   by TaskExecutor's own recursive block/include machinery, not by
    #   sending a flattened script.
    # - looped (loop_kw.items/loop_kw.fileglob/loop_kw.template_kind): each
    #   iteration already goes through its own execute_task_once call;
    #   batching N *iterations* of one task is a distinct, separate
    #   opportunity from batching N *different* tasks (out of scope for
    #   this v1).
    # - until_condition/async_seconds: fundamentally sequential/local
    #   (retry-until-condition and detached-background-process both need
    #   controller-side control flow between attempts/polls).
    # - delegate_to: may target a different exec_host than its neighbors;
    #   conservative - not attempting to prove two delegate_to: values
    #   are equal (they may be templated and only resolvable at runtime).
    # - run_once: only the play's first host actually executes it; other
    #   hosts skip it via TaskExecutor#copy_run_once_register *before*
    #   reaching any batching decision at all. If a run_once: task were
    #   left inside a batch group, a non-first host reaching the *group's
    #   first* task would still trigger the whole group's remote script -
    #   including the run_once: step it should never have run for that
    #   host.
    # - failed_when:: this can retroactively override a task's `failed:`
    #   verdict using data (the module's own result) that's only
    #   available after evaluating a Jinja expression controller-side.
    #   The batch script's own script-side fail-fast (task 2/design's
    #   protocol) can only see a step's raw exit code and its own JSON
    #   `"failed":true`/`false` - it has no way to know failed_when:
    #   would flip that verdict, so a task that should have halted the
    #   host (per failed_when:) could let later batch steps run anyway,
    #   executing real side effects on the target that should never have
    #   happened. Excluding these tasks from batches entirely avoids the
    #   whole class of bug.
    #   changed_when: is deliberately NOT here: it only ever rewrites the
    #   `changed` field, which the script/daemon fail-fast never reads
    #   (it halts on raw `failed` alone), and execute_batch_group already
    #   applies apply_changed_failed_when per member after the batch's
    #   results come back - the same per-member rewrite the solo path
    #   does. Forcing every changed_when:-bearing task solo cost whole
    #   round trips for nothing (changed_when: false on read-only
    #   command:/shell: steps is one of the most common idioms in real
    #   roles). Its one remaining hazard - a changed_when: referencing
    #   an earlier group member's register: - is a data dependency, owned
    #   by references_register? below, which now scans the changed_when:
    #   text itself.
    # - unavailable_module: a role-private `library/*.py` module (see
    #   PythonModuleRunner) dispatches through the py_module plugin with
    #   its OWN uploaded source, not a compiled plugin binary named
    #   after the module - the batch script builder assumes every step
    #   maps to a normal uploaded plugin binary and has no such
    #   resolution, so a batched sr_fingerprint:/blivet: task failed
    #   outright with "Plugin binary not found: sr_fingerprint" instead
    #   of ever reaching python_module_source_for's dispatch. Found
    #   re-testing linux-system-roles.storage after fixing that
    #   resolution's own role_files_dir bug - the module was finally
    #   found, but batching got in the way before dispatch ever saw it.
    # *group_has_registers* reports whether the group being built has
    # already registered anything (see runs_as_action_plugin? below -
    # the only condition that depends on group state, not just the task
    # alone).
    private def self.breaks_run?(task : Task, group_has_registers : Bool) : Bool
      structural_or_dynamic?(task) || needs_controller_control_flow?(task) ||
        off_the_batch_connection?(task) ||
        task.run_once? || retroactive_verdict?(task) ||
        produces_ansible_facts?(task) || runs_as_action_plugin?(task, group_has_registers) ||
        reconfigures_firewall?(task) || resolves_module_at_runtime?(task) ||
        !!task.unavailable_module ||
        # A task that sets its OWN connection variables (task-level,
        # including block vars merged into task.vars) connects
        # differently from its neighbors - a batch script is ONE ssh
        # connection, so such a task must never share one with a task
        # that doesn't (or with one that sets different values). The
        # runtime fingerprint check in execute_batch_group covers
        # runtime-set values (set_fact/include_vars); this static rule
        # keeps the static cases out of the shared round trip entirely.
        # Play-level vars are shared by the whole flat list and so
        # cannot split a group.
        ConnectionSettings::CONNECTION_VAR_KEYS.any? { |key| task.vars.has_key?(key) } ||
        # group_by:/set_stats:/reboot:/raw: - see runs_only_solo? below.
        runs_only_solo?(task)
    end

    # Modules with no remote batch script step at all.
    private def self.runs_only_solo?(task : Task) : Bool
      # reboot:/group_by:/set_stats: ship no plugin binary and are handled
      # entirely controller-side (reboot: drives its own SSH calls,
      # group_by: mutates the shared Inventory, set_stats: writes a
      # controller-side accumulator for the final recap) - none of them
      # can run as a step inside the group's one shared SSH script.
      {"ansible.builtin.reboot", "ansible.builtin.group_by", "ansible.builtin.set_stats"}.includes?(task.module_name) ||
        # raw: - see raw_task? below: its result shape and its capture
        # only exist on the solo path.
        raw_task?(task)
    end

    # The raw: spellings (bare and qualified) - one definition of the set,
    # owned by the parser and shared with TaskExecutor's own raw handling.
    # A task's `action_name` keeps the name as written (raw) while
    # `module_name` is the alias-resolution target
    # (ansible.builtin.shell), so callers check
    # `action_name || module_name`.
    RAW_MODULES = PlaybookParser::RAW_ACTION_MODULES

    # raw: is an ACTION plugin in real Ansible, not a module: it hands the
    # command text to the connection with a pty and returns the connection's
    # own capture - {rc, stdout, stdout_lines, stderr, stderr_lines} with no
    # command-module keys, failing with "non-zero return code" rather than a
    # module msg. TaskExecutor::execute_task_once runs that over the
    # transport itself (execute_raw_direct), so no plugin binary is
    # involved at all - a batch script cannot reproduce the command's own
    # return code and pty capture through a plugin stub, so a grouped raw
    # reported the shell plugin's own cmd/start/end/delta result and
    # "Module failed: The command exited with a non-zero return code."
    # where real printed "Action failed: non-zero return code" (issue
    # #960, adarnimrod.openwrt-bootstrap's `raw: opkg update`), and
    # bootstrapping a host without a runnable plugin failed outright
    # (issue #2795). raw keeps its own group and always takes the solo
    # direct path.
    def self.raw_task?(task : Task) : Bool
      RAW_MODULES.includes?(task.action_name || task.module_name)
    end

    # WHY one helper: both conditions mean the task never
    # executes over the batch group's shared SSH connection
    # to the target - delegate_to:/connection: re-route it
    # elsewhere, and PluginManager's controller-only plugins
    # (fetch:, wait_for_connection:) run on the controller -
    # so neither can be a remote batch script step. Each
    # case's own full reasoning lives in the helpers below.
    private def self.off_the_batch_connection?(task : Task) : Bool
      runs_off_the_target?(task) || runs_on_the_controller?(task) || sets_its_own_port?(task)
    end

    # A `port:` keyword (task/block/play) dials a different port than the
    # group's shared ssh connection - like a connection variable, it must
    # never share a batch round trip.
    private def self.sets_its_own_port?(task : Task) : Bool
      !task.port_kw.value.nil? || !task.port_kw.expr.nil? || !task.port_kw.invalid.nil?
    end

    # A templated action:/local_action: (see Task#templated_action)
    # resolves its Ansible module name only at execution - the batch script
    # path has no such resolution, and a module name that is still a raw
    # `{{ }}` template would fail plugin lookup there.
    private def self.resolves_module_at_runtime?(task : Task) : Bool
      !!task.templated_action
    end

    # delegate_to: may execute against a different host than the batch
    # group's shared connection; connection: re-routes the task the same
    # way. Both always run solo.
    private def self.runs_off_the_target?(task : Task) : Bool
      !!task.delegate_to || !!task.connection || !!task.block_connection
    end

    # fetch: and wait_for_connection: (PluginManager::CONTROLLER_ONLY_PLUGINS)
    # must run on the CONTROLLER regardless of the target: fetch reverses
    # the direction of every other plugin (it SSH-pulls a file FROM the
    # target and writes it to the controller's own filesystem), and
    # wait_for_connection: retries the connection attempt from the
    # controller. A batch group is a single script executed over the
    # target's SSH connection, so a controller-only member emitted as a
    # remote step runs ON THE TARGET - fetch then writes the pulled file
    # into the target's /tmp instead of the controller's, and any later
    # `delegate_to: localhost` task looking for it on the controller finds
    # nothing (found on the modules-data benchmark's "Remove fetched
    # controller copy", where the pull landed in the container, not the
    # controller, only under a long remote run that batched it - an
    # isolation repro used a local connection, which the runner already
    # sends solo). Breaks the run so it never joins a remote group; the
    # runner's own controller-only guard sends its size-1 group back down
    # the solo path where PluginManager dispatches it correctly.
    private def self.runs_on_the_controller?(task : Task) : Bool
      PluginManager.controller_only?(task.module_name)
    end

    # ufw: (community.general.ufw) applies live firewall rules -
    # Ansible runs every task as its own separate SSH connection, so a
    # transient connectivity blip from one rule taking effect (a brief
    # conntrack table flush/reset, a rule that momentarily touches the
    # control connection's own path) only ever risks *that* task's
    # connection, which reconnects fresh for the next one. Batching
    # holds one continuous SSH session open across every task in the
    # group - if a firewall rule anywhere in the middle of a long batch
    # causes even a brief interruption, the *entire* batch's single
    # shared connection can drop and never recover, failing every
    # remaining step in that group along with it (observed running
    # konstruktoid-hardening's UFW rule section: the whole host went
    # unreachable partway through a batched run of consecutive `ufw:`
    # tasks, at a point ansible-playbook's own one-connection-per-
    # task run had already gotten past cleanly). Always its own group
    # trades a little round-trip efficiency for the same safety
    # property Ansible has here unconditionally.
    private def self.reconfigures_firewall?(task : Task) : Bool
      # ufw: applies live firewall rules; sysctl: (ansible.posix.sysctl)
      # can just as easily disrupt live networking when the setting
      # touches netfilter/conntrack state - konstruktoid-hardening's own
      # "Configure conntrack sysctl" task (a `with_dict:` loop over
      # `net.netfilter.nf_conntrack_*` settings, immediately after its
      # UFW rule section) reproduced the identical batched-connection-
      # drop failure mode ufw: tasks already needed this same fix for.
      task.module_name.ends_with?("ufw") || task.module_name.ends_with?("sysctl")
    end

    # template: (and any future action plugin) renders on the
    # *controller*, at batch-*preparation* time - before the single SSH
    # round trip that actually executes any group member remotely. A
    # template referencing an earlier group member's `register:`ed
    # result (konstruktoid-hardening's own "Check if ssh_config.d
    # exits" -> "Configure ssh client" pair, both inside the same
    # `block:`) would render against a vars_context that doesn't have it
    # yet - `references_register?` below can't catch this the way it
    # catches an ordinary task's params/when: referencing it, because
    # the reference lives inside the *template file's own content*
    # (a separate file, never scanned for register-name references at
    # batch-planning time), not in any of the task's own YAML fields.
    #
    # That hazard only points backwards, though: the file can only
    # reference a register some EARLIER member of the group being built
    # produced. When that group has registered nothing yet, there is
    # nothing from THIS group for the file to reference, so a template:
    # is safe to let JOIN the current run - and its own register:, if
    # any, is tracked like any other task's for the members that follow
    # it (a later template: then sees a non-empty register set and
    # splits again). Every other action plugin keeps the unconditional
    # solo rule: their controller-side inputs (copy: content:, assert:'s
    # that:, pause:'s prompt handling, ...) all live in the task's own
    # YAML fields, which `references_register?` already scans, so
    # narrowing the exception to the one plugin whose input is an
    # unscannable external file keeps the rest of the class conservative.
    private def self.runs_as_action_plugin?(task : Task, group_has_registers : Bool) : Bool
      return false if !group_has_registers && task.module_name.ends_with?("template")
      ActionPluginManager.has_action_plugin?(task.module_name)
    end

    # The plugins that publish `ansible_facts` (or top-level registered
    # vars like `services`) as a normal part of *every* run - the full
    # set is every krikri plugin whose result carries ansible_facts:
    # current_container_facts, deploy_helper, ec2_metadata_facts,
    # getent, hostname, mount_facts, package_facts, service_facts,
    # set_fact, virt_net - (unlike a plain register:, which
    # references_register? below already guards) write new
    # facts/variables with no register: name for a later group member's
    # params to be caught referencing. A batch group's member params are
    # all rendered up front, before the single SSH round trip that
    # actually runs any of them - a later member referencing one of
    # these facts (dev-sec os_hardening's own molecule test: `getent:
    # {database: passwd}` immediately followed by tasks reading
    # `ansible_facts.getent_passwd`) would render against whatever that
    # fact was *before* this task ran, not after. Always its own group
    # avoids the whole class of bug, the same way
    # structural_or_dynamic?'s pseudo-modules are.
    #
    # The list has to cover EVERY fact-publishing plugin, not just the
    # obvious gather-modules: a module that publishes facts with no
    # register: name (such as `set_fact:`) leaves a later group member's
    # reference rendered against the PREVIOUS run's value, because a
    # group's member params are rendered before the group's single SSH
    # round trip executes any of them. Real Ansible always merges
    # ansible_facts immediately, so it never batches there; keep this
    # list in sync whenever a new plugin starts publishing facts.
    #
    # service_facts: was missing from this list entirely - real bug
    # found benchmarking geerlingguy.ntp's own "Disable systemd-
    # timesyncd if it's running but ntp is enabled." task, which reads
    # the bare `services` fact (`service_facts:`'s own registered
    # top-level var) in a `when:` immediately after a "Populate service
    # facts." task. Batched together, `services` was still undefined
    # when the `when:` got rendered, so the task always silently skipped
    # - a real behavioral divergence (Ansible correctly ran it),
    # not just wasted work.
    #
    # deploy_helper (issue #2003, mbaran0v
    # .ansible_role_prometheus_nginxlog_exporter): its whole point is the
    # fact it publishes, and the role's very next task templates
    # `deploy_helper.new_release_path`. Batched with that task, the fact
    # was still undefined when the file: task's args rendered, so the run
    # died with "'deploy_helper' is undefined" even though the module
    # itself had just answered changed.
    private def self.produces_ansible_facts?(task : Task) : Bool
      # The simple name after any collection prefix, compared exactly: a module
      # that merely ends in one of these words publishes no facts and must not
      # cost its group a shared round trip.
      simple = task.module_name.split('.').last
      %w[
        current_container_facts deploy_helper ec2_metadata_facts gather_facts
        getent hostname mount_facts package_facts service_facts set_fact setup
        virt_net virt_pool
      ].includes?(simple)
    end

    private def self.structural_or_dynamic?(task : Task) : Bool
      # include_vars: and meta: are controller-side pseudo-modules (they
      # read YAML / act on execution flow - no plugin binary, nothing runs on
      # the target), so like include_tasks/include_role they must never be
      # folded into a batched SSH script. Previously an include_vars: task
      # was treated as batchable, the batch script tried to execute
      # `_include_vars` as a plugin binary on the target, and the whole
      # batch (and run) failed with "Plugin binary not found: _include_vars".
      task.block? || task.include_tasks? || task.include_role? ||
        task.include_vars? || task.meta? || task.validate_argument_spec?
    end

    private def self.needs_controller_control_flow?(task : Task) : Bool
      # loop_kw.nested_sources/loop_kw.flattened/loop_kw.subelements_list/
      # loop_kw.first_found/loop_kw.file: loop keywords whose SOURCE LIST only
      # resolves once the variable context exists (a with_nested: whose
      # entries are `{{ var }}` references, a with_flattened:/with_
      # subelements:/with_first_found:/with_file: source) set none of the
      # three fields originally checked here - so the task was treated as
      # an ordinary batchable step. Real bug found benchmarking
      # gantsign.sdkman: its "create the SDKMAN installation directories"
      # with_nested: over an empty sdkman_users was batched together with
      # the next task ("download candidates", a plain unconditional uri:);
      # execute_batch_group then prepared the looped member's step with
      # `item` unbound, its strict `{{ item[1] }}` param substitution
      # raised, and the group's fail-fast halted the whole batch BEFORE
      # the next member was ever prepared - which then got no batch-cache
      # entry and printed "skipping:" (Ansible: "ok:"), silently
      # dropping a real task's execution. Any empty-list templated
      # with_nested:/with_flattened: task immediately followed by a
      # non-looped task hits this.
      !!(needs_runtime_loop_source?(task) ||
        # A templated async: only becomes seconds after per-host
        # resolution - async_raw set means async, so it must be excluded
        # from batching exactly like a literal async_seconds.
        # `retries:` without `until:` is an attempt loop too - ansible's
        # condition then defaults to `not failed` - so it is excluded for
        # the same sequential-by-nature reason.
        task.until_condition || task.retries_explicit? || task.async_seconds || task.async_raw ||
        # A `timeout:` task must fail the moment its OWN wall-clock limit
        # expires - inside a batch it shares one SSH round trip with its
        # group, whose per-step results only come back as a whole, so a
        # per-task deadline is unenforceable there. Same control-flow
        # class as until:/async: above.
        task.timeout_kw.value || task.timeout_kw.expr)
    end

    # The loop-source half of needs_controller_control_flow?'s original
    # condition (see that method's comment for the gantsign.sdkman bug each
    # field guards against).
    #
    # loop_filetree: a with_filetree: source is a raw directory spec (often
    # `{{ role_path }}/templates/etc/xymon`) that only resolves against the
    # variable context (and the role's own path) when the loop path runs,
    # exactly the sdkman shape above. ipr-cnrs.xymon_server batched its
    # three with_filetree: tasks together with the following plain
    # `service:` task; the group's batch build died on the first loop
    # member's unbound `{{ item.* }}` args, the script never ran, and the
    # trailing non-looped member (the only member that would ever read
    # this mixed group's cache, since each looped member executes through
    # its own loop path and never consults the group) got no cache entry
    # and printed "skipping:" where Ansible ran the task (issue #1151).
    private def self.needs_runtime_loop_source?(task : Task) : Bool
      !!(task.loop_kw.items || task.loop_kw.fileglob || task.loop_kw.template_kind ||
        task.loop_kw.nested_sources || task.loop_kw.together_sources || task.loop_kw.flattened ||
        task.loop_kw.subelements_list || task.loop_kw.first_found || task.loop_kw.file ||
        task.loop_kw.filetree)
    end

    # failed_when: alone (with or without changed_when:) - see
    # breaks_run?'s reasoning for why changed_when: alone batches fine.
    private def self.retroactive_verdict?(task : Task) : Bool
      !!task.failed_when
    end

    # Conservative (over-inclusive, never under-inclusive) whole-word
    # scan for whether *task* references any register: name introduced
    # earlier in the current run, whether the reference is `{{ }}`-
    # wrapped (params:) or bare (when: is a raw Jinja expression, no
    # `{{ }}` wrapper). A false positive here just ends the run one task
    # early (still correct, just slightly less batching); a false
    # negative would be a real data-dependency bug, so every place a
    # task's own text could plausibly reference a variable is scanned:
    # when_condition, every params: value, and the changed_when: text
    # (execute_batch_group evaluates a member's changed_when: AFTER the
    # batch returns, against that member's batch-prep-time vars_context
    # - so a changed_when: referencing an earlier group member's
    # register: would hit an undefined name there and strictly fail the
    # task where Ansible resolves it. failed_when: keeps no such
    # scan: a failed_when:-bearing task never shares a group - see
    # retroactive_verdict? - so its expression can only ever reference
    # registers from before the run started).
    private def self.references_register?(task : Task, seen : Hash(String, Regex)) : Bool
      return false if seen.empty?

      haystacks = [] of String
      haystacks << task.when_condition.to_s if task.when_condition
      haystacks << task.changed_when.to_s if task.changed_when
      task.params.each_value { |v| haystacks << v }
      # A templated action:/local_action: carries its whole free-form
      # string here instead of in params - a `{{ r.stdout }}` reference
      # to an earlier member's register: lives in that raw text.
      haystacks << task.templated_action.to_s if task.templated_action

      seen.each_value.any? do |pattern|
        haystacks.any?(&.matches?(pattern))
      end
    end

    # The identifiers a variable's value can name another variable through -
    # only used to walk that value's own text below.
    private BATCH_VAR_IDENT = /[A-Za-z_][A-Za-z0-9_]*/

    # How many variable-to-variable hops a dependency may hide behind
    # before the walk gives up. A role's vars/main.yml spelling one name in
    # terms of another, that one in terms of a register, is already
    # unusual; anything longer is a cycle or a dead end.
    private BATCH_VAR_HOPS = 8

    # Every text batch-build renders for *task* before ANY member of its run
    # executes: the module args, plus each keyword execute_batch_group's own
    # pre-pass and prepare_batch_step post-validate (become:/become_user:/
    # become_flags:, no_log:, notify:, remote_user:, environment: and the
    # block name chain), since one of those keywords strict-failing on an
    # undefined name fails the task exactly like an arg would.
    private def self.batch_build_texts(task : Task) : Array(String)
      texts = task.params.values

      [task.when_condition, task.changed_when, task.templated_action,
       task.become_kw.expr, task.become_kw.user, task.become_kw.flags, task.become_kw.method,
       task.no_log_expr, task.environment_raw].each do |text|
        texts << text if text
      end
      task.notify.try(&.each { |name| texts << name })
      task.environment.try(&.each_value { |value| texts << value })
      task.inherited_environment.each do |layer|
        if layer.is_a?(String)
          texts << layer
        else
          layer.each_value { |value| texts << value }
        end
      end

      texts
    end

    # Whether *task* reaches a name in *earlier* - the registers a batch run
    # already produced - through a variable whose own value is still
    # unrendered. `references_register?` above scans only the task's own
    # YAML fields, so this one dependency shape is invisible to `plan`:
    # andrewrothstein.luajit's `creates: '{{ luajit_target_exe }}'`, whose
    # role vars/main.yml spells luajit_target_exe in terms of the preceding
    # slurp's `register: luajit_relver` (issue #2387). Ansible has no
    # batching, so it runs that task `changed`; a batch pre-rendered its
    # args before the slurp had run and failed it with "'luajit_relver' is
    # undefined".
    #
    # Unlike the rest of this module this needs the member's variables, so
    # it is answered at run time (TaskExecutor#execute_batch_group) rather
    # than in `plan`. Over-inclusive on purpose - every identifier in the
    # text is a candidate, filter and attribute names included, and a
    # container value is walked as its JSON text so a nested template counts
    # too - because a false positive only costs that run an extra round
    # trip: the member and everything after it still batch among themselves.
    def self.reaches_register_through_vars?(task : Task, vars : Hash(String, JSON::Any), earlier : Enumerable(String)) : Bool
      return false if earlier.empty?

      pending = batch_build_texts(task).map { |text| {text, 0} }
      visited = Set(String).new
      until pending.empty?
        text, hops = pending.pop
        text.scan(BATCH_VAR_IDENT) do |match|
          name = match[0]
          return true if earlier.includes?(name)
          next if hops >= BATCH_VAR_HOPS || !visited.add?(name)
          raw = vars[name]?.try { |value| value.as_s? || value.to_json }
          next unless raw && (raw.includes?("{{") || raw.includes?("{%"))
          pending << {raw, hops + 1}
        end
      end
      false
    end
  end
end
