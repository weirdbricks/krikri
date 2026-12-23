require "./executor"
require "../keyword_message"
require "../needle_lookup"
require "../unsafe_values"
require "../template_syntax_error_text"

module Krikri
  class TaskExecutor
    # One include statement's loaded task list, parked until every host has
    # had its own statement processed. Ansible's linear strategy expands an
    # include once per (file, item) group and then runs the loaded tasks in
    # lockstep across that group's hosts, so every `included:` line prints
    # before the first included task starts and each included task reaches
    # all hosts before the next one begins (issue #1240) - the split-out
    # load result is what lets the flusher reproduce that order.
    #
    # *discriminator* separates loads that are NOT interchangeable even
    # though they share a name: a role's rendered invocation vars/tasks_from
    # are baked into its loaded tasks, so two hosts only share one task list
    # when those agree too.
    struct DeferredInclude
      getter host : Host
      getter path : String
      getter label : String?
      getter discriminator : String
      getter tasks : Array(Task)

      def initialize(@host : Host, @path : String, @label : String?, @discriminator : String, @tasks : Array(Task))
      end
    end

    # ansible_failed_task / ansible_failed_result inside rescue: (and the
    # always: that follows it); they stay bound until the next block failure
    # replaces them, matching real, where they are ordinary host vars set when
    # the rescue is entered.
    private def bind_failure_vars(host : Host) : Nil
      failed = @failed_task_info[host.name]?
      return unless failed
      failed_task, failed_result = failed
      task_view = Hash(String, JSON::Any).new
      # An unnamed task's default display name is its action as written; Ansible's
      # ansible_failed_task.name is the empty string for it.
      unnamed = failed_task.name == (failed_task.action_name || failed_task.module_name) || failed_task.name == failed_task.module_name
      task_view["name"] = JSON::Any.new(unnamed ? "" : failed_task.name)
      task_view["action"] = JSON::Any.new(PlaybookParser.resolve_module_name(failed_task.module_name) || failed_task.module_name)
      args = Hash(String, JSON::Any).new
      failed_task.params.each { |key, value| args[key] = JSON::Any.new(value) }
      task_view["args"] = JSON::Any.new(args)
      @failure_vars[host.name] = {
        "ansible_failed_task"   => JSON::Any.new(task_view),
        "ansible_failed_result" => failed_result.as_h? ? exported_result(failed_result) : failed_result,
      }
      UnsafeValues.mark_value(@failure_vars[host.name]["ansible_failed_result"])
      @hv_generation += 1
    end

    # Stamp an enclosing block's vars:/when: onto any STATIC
    # import_role: directly inside it (see execute_block_multi's call
    # site). A nested block inside the block carries its own stamp via
    # its own execute_block_multi pass.
    private def stamp_block_context_onto_static_imports(block_task : Task, children : Array(Task)) : Nil
      children.each do |child|
        next unless child.include_role? && child.is_static_import?
        if (bvars = block_task.vars) && !bvars.empty?
          merged = bvars.dup
          (child.static_import_block_vars || Hash(String, JSON::Any).new).each { |k, v| merged[k] = v }
          child.static_import_block_vars = merged
          origins = (block_task.vars_origins || Hash(String, VarOrigin).new).dup
          (child.static_import_block_var_origins || Hash(String, VarOrigin).new).each { |k, v| origins[k] = v }
          child.static_import_block_var_origins = origins
        end
        if block_task.when_condition
          chain = block_when_chain(block_task)
          condition = chain.size == 1 ? chain.first : chain.map { |clause| "(#{clause})" }.join(" and ")
          child.block_inherited_when = BlockInheritedWhen.new(condition, chain, block_when_origins(block_task))
          child.add_non_string_when_clauses(block_task.non_string_when_clauses)
        end
      end
    end

    private def execute_block_multi(task : Task, hosts : Array(Host)) : Nil
      # Propagate role context BEFORE the when: partition - a host whose
      # block when: is false prints each child's own "TASK [role : name]"
      # banner via print_skipped_tasks below, which needs the child's
      # role_name set already. Propagation used to sit below the
      # `return if run_hosts.empty?` bail-out, so a fully-skipped block
      # never reached it and its children's banners lost their "role : "
      # prefix (buluma.httpd's "Modify selinux settings" under
      # buluma.roundcubemail, xanmanning.k3s's "Set the control host").
      # The single-host execute_block already propagates before its own
      # skip printing, which is why single-host repros kept passing.
      # always: children print skipped banners on this path too, and
      # without propagation their templated names lose the role's
      # invocation vars (a meta/main.yml dependency's own args, e.g.
      # andrewrothstein.zookeeper-cluster's openjdk_app: jre): the
      # role's defaults/vars/main.yml names still resolved through the
      # play-wide layers, so only dep-arg references collapsed to
      # "<< error 1 - 'x' is undefined >>" markers in the skipped
      # banner - warm runs only, since cold ran the block and the
      # executed path propagates always: right before running it
      # (round 2300431).
      propagate_role_context(task, task.block_tasks || [] of Task)
      propagate_role_context(task, task.always_tasks || [] of Task)
      # A block:/import_role: splice: the block's vars:/when: must reach
      # the tasks the import loads at run time - the statement itself
      # carries no block context (its parse-time parent is lost once
      # the role loads), so stamp the block's vars onto the statement
      # NOW; run_include_role_once merges them under its own vars:.
      stamp_block_context_onto_static_imports(task, task.block_tasks || [] of Task)
      stamp_block_context_onto_static_imports(task, task.always_tasks || [] of Task)

      skip_conditions = Hash(String, String).new
      run_hosts, skip_hosts = partition_by_when(task, hosts, inherit_on_error: true, skip_conditions: skip_conditions)

      skip_hosts.each do |host|
        # A block's when: is inherited by every task inside block: and
        # always: (verified against ansible-playbook) - rescue: is
        # left alone since it only ever runs if the block itself
        # actually failed, which can't happen when it never ran at all.
        # Per-host failing clause, not the block's merged chain: real
        # reports only the clause of the inherited list that evaluated
        # False (see execute_block's own note, issue #1733).
        failed_clause = skip_conditions[host.name]? || task.when_condition
        print_skipped_tasks(task.block_tasks || [] of Task, host, failed_clause, task)
        print_skipped_tasks(task.always_tasks || [] of Task, host, failed_clause, task)
      end
      return if run_hosts.empty?

      failed_before = Hash(String, Int32).new
      run_hosts.each { |host| failed_before[host.name] = @results[host.name]["failed"] }
      include_failures_before = Hash(String, Int32).new
      run_hosts.each { |host| include_failures_before[host.name] = @strategy_include_failures[host.name] }
      # A host can already be booked UNREACHABLE by the eager pre-upload
      # pass (or by an earlier task) without having lost a connection
      # here: only a body task that actually reports one takes the host
      # out of the play (see chain_hosts below).
      unreachable_before = Hash(String, Int32).new
      run_hosts.each { |host| unreachable_before[host.name] = @results[host.name]["unreachable"] }
      # Same block-level notify: tracking as execute_block's own
      # changed_before - see that method's comment.
      changed_before = Hash(String, Int32).new
      run_hosts.each { |host| changed_before[host.name] = @results[host.name]["changed"] }

      # A body task's failure only counts toward max_fail_percentage:
      # when no rescue:/always: is left to run for the host - with a
      # chain pending, Ansible lands the host in RESCUE/ALWAYS instead of
      # booking it into _tqm._failed_hosts, and never books it later
      # either (see @chain_pending_failures).
      if task.rescue_tasks || task.always_tasks
        with_pending_chain { run_task_batch(task.block_tasks || [] of Task, run_hosts) }
      else
        run_task_batch(task.block_tasks || [] of Task, run_hosts)
      end

      block_failed = Hash(String, Bool).new
      run_hosts.each { |host| block_failed[host.name] = @halted_hosts.includes?(host.name) }

      # A host that became UNREACHABLE in the body is out of the play
      # entirely: ansible runs neither rescue: nor always: for it
      # (live-verified vs 2.21.6 on the #1703 corpus case), and entering
      # either would only report the same unreachable a second time. A
      # host the pre-upload pass booked but whose body only delegated
      # never lost its connection, so it stays in the chain. The same
      # applies to a rescue: task that dials and loses the host, so the
      # always: section recomputes the set below.
      lost_here = ->(host : Host) { @results[host.name]["unreachable"] > unreachable_before[host.name] }
      chain_hosts = run_hosts.reject { |host| lost_here.call(host) }

      if (rescue_tasks = task.rescue_tasks) && chain_hosts.any? { |host| block_failed[host.name] }
        rescue_hosts = chain_hosts.select { |host| block_failed[host.name] }
        rescue_hosts.each { |host| @halted_hosts.delete(host.name) }

        # Same as execute_block's single-host path: the block-body
        # failure moves into "rescued" as soon as rescue: is ENTERED,
        # not only when the rescue then succeeds (live-verified against
        # ansible-core 2.19.12, round173 - failing block + failing
        # rescue recaps as `failed=1 rescued=1`).
        rescue_hosts.each do |host|
          recovered = @results[host.name]["failed"] - failed_before[host.name] -
                      (@strategy_include_failures[host.name] - include_failures_before[host.name])
          if recovered > 0
            @results[host.name]["failed"] -= recovered
            @results[host.name]["rescued"] += recovered
          end
        end

        propagate_role_context(task, rescue_tasks)
        rescue_hosts.each { |host| bind_failure_vars(host) }
        # A rescue: failure still leaves the always: section to run when
        # the block has one, so it doesn't count either - but without an
        # always: it lands the host COMPLETE in Ansible and DOES count.
        if task.always_tasks
          with_pending_chain { run_task_batch(rescue_tasks, rescue_hosts) }
        else
          run_task_batch(rescue_tasks, rescue_hosts)
        end

        rescue_hosts.each do |host|
          block_failed[host.name] = @halted_hosts.includes?(host.name)
        end
      end

      if always_tasks = task.always_tasks
        # A rescue: that lost the connection took the host out of the
        # play too, so recompute rather than reusing chain_hosts.
        always_hosts = run_hosts.reject { |host| lost_here.call(host) }
        always_hosts.each { |host| @halted_hosts.delete(host.name) }
        propagate_role_context(task, always_tasks)
        run_task_batch(always_tasks, always_hosts)
        run_hosts.each { |host| block_failed[host.name] ||= @halted_hosts.includes?(host.name) }
      end

      notify_hosts_if_changed(task, run_hosts, changed_before)

      run_hosts.each do |host|
        lost = lost_here.call(host)
        @halted_hosts.delete(host.name)
        # new_failure: false - this re-books the halt the chain's own
        # failure already earned; its @chain_pending_failures
        # classification must survive.
        # force_halt for a host the transport lost: that is not a failed
        # task, so the block's own ignore_errors: must not un-halt it -
        # ansible only has ignore_unreachable: for that, and leaving it
        # un-halted made every later task report the same unreachable
        # again (live-verified vs 2.21.6).
        halt_if_failed(task, host, block_failed[host.name] || lost, force_halt: lost, new_failure: false)
      end
    end

    # Guards runtime include_tasks:/include_role: recursion. ansible-core
    # has no cycle check on dynamic includes: self/mutual recursion runs
    # until Python's recursion limit trips (rc=250, "maximum recursion
    # depth exceeded"). krikri used to blow the Crystal stack (SIGSEGV for
    # include_tasks, Stack overflow for include_role); this caps the
    # nesting at MAX_RUNTIME_INCLUDE_DEPTH per fiber and raises the
    # same visible [ERROR] line + rc=250 through WholeRunLoadRefusal.
    MAX_RUNTIME_INCLUDE_DEPTH = 248
    @@runtime_include_depths = {} of Fiber => Hash(String, Int32)

    private def with_runtime_include_depth_guard(kind : String, & : -> T) : T forall T
      fiber = Fiber.current
      depths = @@runtime_include_depths[fiber] ||= Hash(String, Int32).new
      depth = (depths[kind]? || 0) + 1
      if depth > MAX_RUNTIME_INCLUDE_DEPTH
        raise RuntimeRecursionError.new(kind)
      end
      depths[kind] = depth
      begin
        yield
      ensure
        if depth <= 1
          depths.delete(kind)
          @@runtime_include_depths.delete(fiber) if depths.empty?
        else
          depths[kind] = depth - 1
        end
      end
    end

    private def execute_include_tasks_multi(task : Task, hosts : Array(Host)) : Nil
      with_runtime_include_depth_guard("tasks") { execute_include_tasks_multi_impl(task, hosts) }
    end

    private def execute_include_tasks_multi_impl(task : Task, hosts : Array(Host)) : Nil
      include_display_name, include_label = render_task_display_names(task, hosts.first)
      Krikri::OutputBanner.banner("TASK [#{include_label}]")
      Krikri::ProfileTasks.record_task_start(task, include_display_name)
      print_task_path(task)

      # Real converts the include task's `throttle:` as it queues it,
      # before the when: that would skip the include - so a bad value ends
      # the run at this banner rather than after the `skipping:` lines the
      # include's hosts print (issue #2663).
      validate_throttle!(task, hosts)

      skip_conditions = Hash(String, String).new
      run_hosts, skip_hosts = partition_include_by_when(task, hosts, skip_conditions)

      skip_hosts.each do |host|
        # Real's default callback dies exporting a when:-skipped include
        # whose no_log: rendered to the omit sentinel, so the line never
        # prints - only the dispatch warning does (see
        # #skipped_result_callback_dropped?; issue #2378). Decided on this
        # host's live vars so a defined falsy no_log still prints normally;
        # a context that cannot be built keeps the line rather than
        # guessing, since a wrongly dropped line loses output real shows.
        vars_context = begin
          build_vars_context(task, host)
        rescue VariableSubstitutor::FilterEngine::UnknownFilterError
          nil
        end
        dropped = vars_context ? skipped_result_callback_dropped?(task, item_level: false, vars_context: vars_context) : false
        # Real's callback dumps a skipped include's cleaned result at -v
        # like any other module's, so it takes the same module-keyed suffix
        # rule as the general task path (issue #2894).
        unless dropped
          puts Krikri::Oneline.skip_line(host.name,
            skipped_line_suffix_for(task, host, skip_conditions[host.name]?, no_log: skipped_no_log?(task, vars_context))).colorize(:cyan)
        end
        @results[host.name]["skipped"] += 1
        # A skipped include still registers its skip result (issue #888):
        # Ansible's register fires for the skipped include too, so a later
        # `when: reg is defined`/`reg is succeeded` sees the skip shape, not
        # an undefined name.
        register_skip_result(task, host, skip_conditions[host.name]?)
      end

      run_groups = Hash(String, Array(Host)).new { |hash, key| hash[key] = [] of Host }
      # Per-host resolved no_log for the included: line's censored-item
      # suffix - the suffix appears for ANY no_log include, looped or not
      # (issue #805), so the batched path needs each host's resolution
      # before its group's line prints (see the suffix at both print sites
      # below).
      no_log_by_host = {} of String => Bool
      run_hosts.each do |host|
        begin
          vars_context = build_vars_context(task, host)
        rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
          # Same degrade-to-one-clean-failed-task shape as execute_task's
          # own build_vars_context rescue (0.9.885): the include_tasks:
          # statement's own `vars:` block used an unknown filter (e.g. a
          # role-local filter like stackhpc.luks's luks_key), Ansible
          # fails just that include task with "No filter named 'X'." -
          # nothing here caught it, so the whole process crashed out of
          # run_task_batch instead. Only THIS host fails; the rest of
          # run_hosts still proceed (same per-host swallow partition_by_
          # when's own WhenEvaluationError rescue below uses).
          swallow_when_error(task, host, WhenEvaluationError.new(ex.message || "Failed to render task vars"), pre_keyword: false)
          next
        end
        substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
        # Real post-validates the include task's own run_once:/check_mode:/
        # diff: keywords after the conditional passes and before the file is
        # loaded, so an unconvertible value fails the include_tasks:
        # statement itself, per host that was not skipped (live-verified vs
        # 2.21.6, issue #1467).
        if result = include_keyword_failure(task, host, vars_context)
          replay_include_statement_readings(host)
          finish_single_task(task, host, result, vars_context: vars_context)
          next
        end
        no_log_by_host[host.name] = resolve_task_no_log(task, vars_context)
        # The path render's own fact readings are held back like the when:
        # clause's (issue #974): real attaches them to the include task's
        # result, and the strategy's "included:" display never shows a
        # result's warnings - so a RUNNING include prints none of them
        # (issue #1187: zhan9san.jenkins's
        # `file: "setup-{{ ansible_os_family | lower }}.yml"` include that
        # loaded printed a spurious INJECT_FACTS_AS_VARS block where
        # ansible-playbook printed none), while a FAILED one does
        # (live-verified vs 2.21.6: the same include with its file missing
        # prints the block before its [ERROR] line).
        ResultDisplay.begin_deferred_fact_deprecations
        file_rel = begin
          with_include_tasks_path_site(task) do
            substitutor.substitute(task.include_file.as(String), strict: true)
          end
        rescue ex : UndefinedVariableError
          # Ansible fails the include task at task-args finalization when
          # its path template references an undefined variable, before any
          # file lookup happens - a non-strict render turns the var into
          # the literal text "undefined" and reports the rendered name as
          # missing instead (live-verified vs 2.19.11). A failed include
          # shows what it captured, so the held readings print here.
          hold_include_statement_readings(host)
          fail_include_tasks_undefined_var(task, host, ex)
          next
        rescue ex
          ResultDisplay.finish_deferred_fact_deprecations(flush: true)
          raise ex
        end
        raise_include_tasks_non_string_file_crash(task) if task.include_file_native
        hold_include_statement_readings(host)
        resolved_path = PlaybookParser.resolve_include_path(file_rel, task.include_file_dir.as(String), File.expand_path(@playbook_dir))

        unless File.exists?(resolved_path)
          fail_include_tasks_file_not_found(task, host, resolved_path, print_lines: !task_has_loop?(task))
          next
        end

        run_groups[resolved_path] << host
      end

      run_groups.each do |resolved_path, group_hosts|
        begin
          text = Vault.maybe_decrypt(File.read(resolved_path))
          UnsafeValues.mark_yaml_text(text, resolved_path)
          yaml = begin
            YAML.parse(text)
          rescue ex : YAML::ParseException
            raise YamlSyntaxError.new(resolved_path, text, ex)
          end
          # A comment-only (or entirely blank) tasks file - Ansible
          # treats this as zero tasks, not an error (ansistrano.deploy's
          # own tasks/empty.yml, deliberately shipped as a no-op include
          # target for every before_*/after_* hook point a caller
          # doesn't override - see #resolve_include_path's own comment
          # for the sibling fix found in the same round). YAML.parse
          # returns a bare `nil` document for comment-only content, NOT
          # an empty array, so this can't just be folded into the
          # `unless yaml.as_a?` check below without also accepting a
          # genuinely malformed (e.g. a bare scalar/mapping) tasks file.
          if yaml.raw.nil?
            # Zero tasks is a *successful* include: the include task
            # itself still counts `ok` (see the credit after parse_tasks
            # below for why the credit lives there and not up at group
            # assembly time).
            group_hosts.each { |host| @results[host.name]["ok"] += 1 }
            # A zero-task include still completed its own non-skipped result
            # per host, so it marks the dependency tally (issue #320).
            group_hosts.each { |host| mark_role_dep_ran(task, host) }
            # Ansible's v2_playbook_on_include still fires for a zero-task
            # file (pgvillage.linux's shipped-empty hook targets, #308):
            # the include registered, it just has nothing further to run,
            # so the `included:` line prints here exactly like it does
            # after a successful parse below.
            connection_names = group_hosts.map { |host| host.name }
            # The no_log include's included: line carries the censored-item
            # suffix even with no loop item (issue #805) - resolved per the
            # group's first host (ansible groups IncludedFiles by their
            # special vars, so a per-host templated no_log split would be
            # separate lines; krikri's path grouping keeps one line).
            included_label = no_log_by_host[group_hosts.first.name]? ? "(censored due to no_log)" : nil
            suffix = included_label ? " => (item=#{included_label})" : ""
            puts "included: #{resolved_path} for #{connection_names.join(", ")}#{suffix}".colorize(:cyan)
            group_hosts.each { |host| register_include_result(task, host) }
            # A running include's "included:" display never shows the
            # readings its statement captured - real drops them with the
            # result, so they die here.
            group_hosts.each { |host| drop_include_statement_readings(host) }
            next
          end
          unless yaml.as_a?
            group_hosts.each do |host|
              fail_include_non_list(task, host, resolved_path)
            end
            next
          end

          inherited = include_inherited_play(task)
          included_tasks = PlaybookParser.parse_tasks(yaml.as_a, inherited, "task in included #{resolved_path}", File.dirname(resolved_path), include_parse_vars(task), role_path: task.role_path, playbook_dir: @playbook_dir, source_file: File.expand_path(resolved_path), source_map: YamlSourceMap.scan(text))

          apply_include_attrs(task, included_tasks)
          # A dict-form name's inner tags:/when: inherit onto the loaded
          # tasks (a roles:-entry's inherit the same way - see
          # RoleLoader.apply_role_when / the tags stamp in load_role).
          if (dict_tags = task.dict_role_tags) && !dict_tags.empty?
            included_tasks.each do |loaded_task|
              loaded_task.tags = (loaded_task.tags + dict_tags).uniq
              loaded_task.inherited_tags = ((loaded_task.inherited_tags || [] of String) + dict_tags).uniq
            end
          end
          if (dict_when = task.dict_role_when)
            included_tasks.each do |loaded_task|
              own = loaded_task.when_condition_list || (loaded_task.when_condition ? [loaded_task.when_condition.as(String)] : [] of String)
              loaded_task.when_condition_list = [dict_when] + own
              loaded_task.when_condition = loaded_task.when_condition ? "(#{dict_when}) and (#{loaded_task.when_condition})" : dict_when
            end
          end

          propagate_include_task_vars(task, included_tasks)

          # The included tasks' own `name:` strings are NOT pre-substituted
          # here - same rationale as run_include_tasks_once's matching note
          # below: an eager pass baked names once per file against a
          # representative host's include-entry context, which permanently
          # froze any name referencing a fact the included file's own
          # earlier tasks set (or a per-host value) to that one moment.
          # Banners render lazily at print time instead, per host.

          propagate_role_context(task, included_tasks)

          # Tag selection over the run-time-loaded tasks - see
          # #filter_runtime_loaded.
          included_tasks = filter_runtime_loaded(included_tasks, task)

          # The include_tasks: task itself counts as one `ok` per host in
          # the recap, matching Ansible and the single-host
          # execute_include_tasks path - but only once the file has
          # actually parsed. Crediting at group-assembly time (the old
          # spot) double-counted a load-time failure: an included file
          # referencing a role that isn't installed (buluma.tomcat's
          # instance.yml import_role: buluma.service, round 979000) made
          # fail_include below book failed= on top of the already-credited
          # ok=, recapping ok=46 failed=1 where Ansible - which
          # counts the include task as failed only - recaps ok=45 failed=1
          # (verified live against ansible-core 2.19.11).
          group_hosts.each { |host| @results[host.name]["ok"] += 1 }
          # Same tally credit as the zero-task branch above: this host
          # completed the include statement's own non-skipped result
          # (issue #320).
          group_hosts.each { |host| mark_role_dep_ran(task, host) }
          # The include's own registered result goes down BEFORE the
          # included tasks run, matching Ansible (issue #888).
          group_hosts.each { |host| register_include_result(task, host) }

          connection_names = group_hosts.map { |host| host.name }
          # Same no_log censored-item suffix as the zero-task branch above
          # (issue #805).
          included_label = no_log_by_host[group_hosts.first.name]? ? "(censored due to no_log)" : nil
          suffix = included_label ? " => (item=#{included_label})" : ""
          puts "included: #{resolved_path} for #{connection_names.join(", ")}#{suffix}".colorize(:cyan)
          group_hosts.each { |host| drop_include_statement_readings(host) }

          run_task_batch(included_tasks, group_hosts)
        rescue ex : HandlerNotFoundError
          # A notify: naming a nonexistent handler aborts the whole run
          # (Ansible's own behavior) - it must not be swallowed
          # into a per-task "Failed to load included tasks" failure just
          # because the notifying task came from an included file. This
          # is the one path that made the pre-0.9.600 parse-time check
          # miss the case entirely.
          raise ex
        rescue ex : MetaWhenFatalError
          # A meta: task's raising when: ABORTS the whole run (see
          # meta_when_fatal) - it is never an include load failure, so it
          # must reach krikri-playbook's own rescue the same way.
          raise ex
        rescue ex : RemovedModuleError
          # A tombstone-removed module reached at RUN time through the
          # included file is the include task's own fatal failure in
          # Ansible (one fatal: line per host, failed=1, play halts for
          # that host, rc=2) - not the whole-run load refusal a top-level
          # occurrence is, so this must not ride the UnresolvedModuleError
          # bypass below.
          fail_include_removed_module(task, group_hosts, ex)
        rescue ex : RemovedActionError
          # A bare `include:` inside the loaded file is the include task's
          # own fatal failure in Ansible (one [ERROR]+Origin block on
          # STDOUT, then a changed+msg fatal: line, live-verified vs
          # 2.21.6), not the whole-run refusal a top-level occurrence is.
          fail_include_removed_module(task, group_hosts, ex)
        rescue ex : RoleNotFoundError
          # A static import_role: inside the included file whose role
          # resolves nowhere is the include task's own fatal failure in
          # Ansible too (single "[ERROR]" block on STDOUT, then a
          # changed+msg fatal: line, live-verified vs 2.21.6) - not a
          # "Failed to load included tasks" degradation.
          fail_include_not_found(task, group_hosts, ex)
        rescue ex
          WholeRunLoadRefusal.rethrow(ex)
          group_hosts.each do |host|
            fail_include(task, host, "Failed to load included tasks: #{ex.message}")
          end
        end
      end
    end

    # Runs *task* against every host in *hosts* concurrently instead of
    # one at a time, via a bounded pool of fibers (same Channel-gated
    # shape as gather_facts_for_all_hosts's Stage A parallelism) capped at
    # @forks. Safe with no locks: only one fiber runs Crystal code at any
    # instant (cooperative scheduling), and every per-host mutation this
    # touches (@results[host.name], @registered_vars[host.name],
    # @facts[host.name], @batch_cache[host.name], @halted_hosts.add) is
    # either a disjoint pre-seeded hash key or a Set#add with no yield
    # point mid-operation - never actually racing.
    #
    # Shared-Task field writes are safe too, audited for exactly that:
    # the per-host-looking ones (execute_include_role's/item binding,
    # run_include_tasks_once's name substitution and vars: injection)
    # all hit Task objects parsed FRESH inside that same per-host call,
    # and the writes onto SHARED block children (inherit_when_condition,
    # propagate_role_context, execute_include_tasks_multi's include_vars
    # injection) assign host-INDEPENDENT values idempotently (their own
    # guards converge on one final value no matter how hosts interleave)
    # with no yield point mid-write - and every one of those sites runs
    # before this dispatch anyway. render_task_vars deliberately renders
    # into the per-call vars_context copy, never back into task.vars,
    # so no host's templated values can ever bake into a shared Task.
    #
    # The one real hazard is stdout: each host's fiber redirects its own
    # output to a private buffer via OutputRouting (so concurrent hosts'
    # lines never interleave), then every buffer is flushed in *hosts*
    # order only after every fiber has finished - output stays stable
    # regardless of which host's SSH round trip actually finished first.
    # SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #22: dispatch via the
    # `@host_worker_pool`'s persistent per-host fibers (one spawn per
    # host for the executor's lifetime) instead of spawning a fresh
    # fiber per (task, host) pair. The per-call gate is preserved so
    # `@forks` still bounds concurrency - the gate lives INSIDE the
    # worker loop now, so workers serialize on it the same way the old
    # per-call spawn pattern did, but the worker fiber itself survives
    # across tasks.
    private def task_role_prefix(task : Task) : String
      role_name = task.role_name
      return "" unless role_name
      return "" if task.module_name == "_include_role"
      "#{role_name} : "
    end

    # ansible-playbook -vv prints `task path: <abs playbook>:<line>`
    # right after each TASK banner (and for the implicit Gathering Facts
    # task, the play's own location). Best-effort: tasks parsed without a
    # source position print nothing.
    private def print_task_path(task : Task) : Nil
      return unless Krikri::RunOptions.verbosity >= 2
      # The `task path:` line is default-callback -v output; the oneline
      # callback has no verbose rendering of its own.
      return if Krikri::Oneline.enabled?
      return unless (file = task.source_file) && task.source_line > 0
      puts "task path: #{File.expand_path(file)}:#{task.source_line}"
    end

    # Carries a dynamic include_tasks: statement's vars: into the tasks its
    # file loaded, at ansible-core's INCLUDE-PARAMS tier (Task#include_params;
    # see that property's comment for why this cannot be Task#vars - a
    # set_fact would win there), ORIGINS included. A nested include's tasks
    # receive the whole chain: the outer include's params plus this
    # statement's own vars:, innermost last, so the inner include's value
    # wins exactly like Task#get_include_params' parent-chain merge. The
    # origins are what ansible's error chain reports when one of the values
    # fails to render, because every stored value is tagged with the position
    # it was written at and the innermost stanza of a finalization chain
    # points there rather than at the task that read it (issue #2346,
    # buluma.perforce's `_perforce_key_dir: "{{
    # _perforce_rpm_key_dir.path }}"` on the include statement, failing
    # inside the included get_url's dest:). Without the origins the
    # var-definition scan behind that stanza finds the value but no defining
    # site and drops the stanza. An include_role: already carries both (its
    # own vars_origins slice).
    private def propagate_include_task_vars(task : Task, included_tasks : Array(Task)) : Nil
      own = task.include_vars
      inherited = task.include_params
      return if own.nil? && inherited.nil?

      effective = Hash(String, JSON::Any).new
      inherited.try(&.each { |key, value| effective[key] = value })
      own.try(&.each { |key, value| effective[key] = value })
      return if effective.empty?

      included_tasks.each do |included_task|
        params = included_task.include_params ||= Hash(String, JSON::Any).new
        # A nested include statement's parser aliases Task#vars and
        # Task#include_vars to one hash; duplicating `vars` before the
        # inherited params are merged in keeps that statement's own vars:
        # intact for the file IT goes on to load (otherwise the outer
        # include's value would overwrite the inner one).
        included_task.vars = included_task.vars.dup unless included_task.include_vars.nil?
        effective.each do |key, value|
          params[key] = value
          # The value also rides Task#vars so it renders through the same
          # eager pass a task's own vars: gets (attribution and lazy-miss
          # handling included); build_vars_context re-seeds the raw value
          # after the set_fact/include_vars tier so the include-params rank
          # above those layers is preserved.
          included_task.vars[key] = value
          # The include-params tier's own defining site wins over the
          # included task's same-named `vars:` site, since the include value
          # is the one that survives on the precedence ladder.
          if origin = task.vars_origins[key]?
            included_task.vars_origins[key] = origin
          end
        end
      end
    end

    # Threads an include statement's own loop binding into every task
    # *loaded* from it. Ansible's IncludedFile inherits its parent's
    # task_vars, so the included tasks template `item` (or the custom
    # loop_control.loop_var, which REPLACES "item" - see the task-loop
    # sites in executor_loops.cr) and loop_control.index_var; each loaded
    # task's own `vars:` still wins. Every path that loads a file or role
    # at run time has to bind them itself, because run_task_list ->
    # execute_task rebuilds a fresh vars_context per task from play/host/
    # registered/task vars, which would not otherwise see this statement's
    # iteration. pgvillage.keepalived's "Restart keepalived on one host at
    # a time" handler (a looped include_tasks: with a loop_var) had no
    # binding at all on the handler path, so its included file's first
    # task failed with "'keepalived_restart_host' is undefined" where real
    # ansible restarted keepalived (issue #2480).
    private def propagate_include_loop_binding(include_task : Task, vars_context : Hash(String, JSON::Any), loaded : Array(Task), item_tagged_paths : Array(Array(String)) = [] of Array(String)) : Nil
      return if loaded.empty?
      loop_var = include_task.loop_var || "item"
      item_value = vars_context[loop_var]?
      return unless item_value
      index_var = include_task.index_var
      index_value = index_var ? vars_context[index_var]? : nil
      loaded.each do |loaded_task|
        loaded_task.vars[loop_var] = item_value
        loaded_task.vars[index_var] = index_value if index_var && index_value
        loaded_task.vars["ansible_loop_var"] = JSON::Any.new(loop_var)
        loaded_task.vars["ansible_index_var"] = JSON::Any.new(index_var) if index_var
        unless item_tagged_paths.empty?
          loaded_task.inherited_loop_item_fact = {loop_var, item_tagged_paths}
        end
      end
    end

    # Substitutes each *notify_list* entry against *task*'s own
    # vars_context before handing it to HandlerRunner - `task.notify` is
    # set once at parse time from raw YAML strings and was never
    # substituted anywhere before this, so a templated notify: (the
    # `prometheus.prometheus` collection's own internal `_common` role
    # idiom: `notify: "{{ ansible_parent_role_names | first }} : Restart
    # {{ _common_service_name }}"`) never matched the handler it was
    # meant to trigger at all - the handler simply never ran. Lazy, same
    # pattern as #render_task_name_for_display: only builds a
    # vars_context (not otherwise available at every one of this
    # method's three call sites, which don't all already have one in
    # scope) when at least one entry actually needs it. Found live
    # investigating round 28's prometheus.prometheus.pushgateway.
    private def render_include_role_vars(vars : Hash(String, JSON::Any)?, vars_context : Hash(String, JSON::Any), host_name : String) : Hash(String, JSON::Any)
      return Hash(String, JSON::Any).new unless vars

      # The fix above (rendering each entry via
      # render_include_role_var_value) still only worked when a vars:
      # entry referenced something ALREADY in vars_context - a sibling
      # entry from the SAME vars: block wasn't visible yet, because
      # each was rendered one at a time straight against the original
      # (unmodified) vars_context. A Hash has no meaningful evaluation
      # order to Jinja - Ansible's per-key lazy templating lets a
      # vars: entry reference another regardless of which is written
      # first in the YAML - but this did: linux-system-roles.logging's
      # own `vars:` declares `rsyslog_custom_config_files: "{{
      # __custom_config_files + logging_custom_config_files }}"`
      # BEFORE the `__custom_config_files:` entry it depends on, so
      # `__custom_config_files` looked up as whatever vars_context
      # already had for that name (nothing) instead of this same
      # include_role's own sibling definition - `rsyslog_custom_config_files`
      # ended up "{{ }}" (undefined) concatenated with logging_custom_
      # config_files, silently mis-rendering to the empty list's own
      # STRING representation "[]" rather than a real empty array
      # (surfaced when `| flatten` then split that 2-character string
      # into two bogus loop items "[" and "]", each fed to `copy: src:`
      # as a nonexistent file path). Mirrors build_vars_context +
      # render_task_vars's own pattern for a regular task's vars: -
      # seed every sibling's raw value into a scratch context FIRST,
      # then render each key against that (so a forward reference sees
      # the other's raw text and recursively re-renders it, the same
      # way render_task_vars's substitutor lookups already do).
      scratch = vars_context.dup
      vars.each { |key, value| scratch[key] = value }

      rendered_vars = Hash(String, JSON::Any).new
      vars.each_key do |key|
        rendered_vars[key] = render_include_role_var_value(scratch[key], scratch, host_name)
      end
      rendered_vars
    end

    # Recurses into a vars: value so a list-of-dicts (e.g. `service_
    # list:` on robertdebock.node_red's `import_role: name: robertdebock.
    # service`, each entry with its own `{{ node_red_service }}`-style
    # fields) gets every nested String leaf rendered, not just a
    # top-level scalar. Previously only checked `value.raw.as?(String)`
    # directly, so any Array/Hash-shaped var passed through completely
    # unrendered - every `{{ }}` inside it landed on the included role
    # literally, showing up downstream as the string "undefined" once
    # VariableLookup gave up resolving it.
    private def render_include_role_var_value(value : JSON::Any, vars_context : Hash(String, JSON::Any), host_name : String) : JSON::Any
      case raw = value.raw
      when String
        return value unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
        if native = evaluate_bare_mustache_preserving_type(raw, vars_context)
          return native
        end
        substitutor = VarSubstitutor.new(vars: vars_context, host_name: host_name)
        # An invocation var whose render hits an UNDEFINED variable stays
        # RAW here: real keeps role-entry `vars:` lazy templates (no fail
        # at include time - live-verified vs 2.19.11, an
        # `import_role:`/`include_role:` `vars:` entry referencing an
        # undefined name lets the include succeed and the CHILD task's
        # own name render produce the error marker with the Origin at
        # the playbook's vars: entry). The old lenient substitute
        # collapsed the value to the string "undefined" instead, so the
        # child banner showed "Q undefined" with no warning block at
        # all. Other (non-undefined) render failures keep the old
        # lenient render.
        rendered = begin
          substitutor.substitute(raw, strict: true)
        rescue UndefinedVariableError
          return value
        rescue
          substitutor.substitute(raw)
        end
        parsed = (rendered.starts_with?('{') || rendered.starts_with?('[')) ? (JSON.parse(rendered) rescue nil) : nil
        parsed || VariableSubstitutor::Rerender.rendered_value(raw, rendered)
      when Array
        JSON::Any.new(raw.map { |item| render_include_role_var_value(item, vars_context, host_name) })
      when Hash
        rendered_hash = Hash(String, JSON::Any).new
        raw.each { |k, v| rendered_hash[k] = render_include_role_var_value(v, vars_context, host_name) }
        JSON::Any.new(rendered_hash)
      else
        value
      end
    end

    # A tasks_from:/vars_from:/defaults_from:/handlers_from: value is a
    # plain template real resolves before it compiles the role
    # (IncludeRole.get_block_list templates the whole from_files dict),
    # so `vars_from: "{{ alias }}"` names the resolved file. A value that
    # does not render is passed through as written, the same fallback
    # tasks_from: has always had here.
    private def render_role_from_name(raw : String?, substitutor : VarSubstitutor) : String?
      return raw unless raw && raw.includes?("{{")
      substitutor.substitute(raw) rescue raw
    end

    # Ansible registers a RESULT for a successful include_tasks:/include_role:
    # statement itself (issue #888: krikri used to leave the name undefined,
    # so any later `when:` referencing it died with "'x' is undefined" where
    # real proceeded; the register goes down before the included tasks run,
    # matching real's ordering, and a task inside the included file sees it
    # too). ansible-core 2.21.6's UnifiedTaskResult exports only `changed`
    # and `failed` for this result: its include_file/include_args fields carry
    # no export metadata (ansible/_internal/_task.py), so the 2.19-era
    # `include`/`include_args` keys are gone (live-verified vs 2.21.6 for
    # both include_tasks: and include_role:). register_result supplies the
    # `failed: false`.
    private def register_include_result(task : Task, host : Host) : Nil
      register_name = task.register
      return if register_name.nil? || register_name.empty?
      return if task.is_static_import?

      register_result(host, register_name, JSON::Any.new({"changed" => JSON::Any.new(false)} of String => JSON::Any))
    end

    # A looped include's per-iteration entry inside the registered aggregate:
    # only Ansible's loop bindings (ansible_loop_var + the item under the
    # loop var's name), the same convention the ordinary looped task register
    # uses (append_loop_item_bindings). 2.21.6's UnifiedTaskResult export no
    # longer carries include/include_args (see #register_include_result), and
    # register_result supplies changed/failed.
    private def include_loop_success_entry(task : Task, item : JSON::Any, idx : Int32) : JSON::Any
      entry = Hash(String, JSON::Any).new
      append_loop_item_bindings(task, entry, item, idx)
      JSON::Any.new(entry)
    end

    # A looped include's per-iteration when:-skip entry: the ordinary skipped
    # register shape plus the loop bindings (live-verified vs 2.19.11).
    private def include_loop_skip_entry(task : Task, item : JSON::Any, idx : Int32) : JSON::Any
      condition = @last_false_condition
      false_condition = condition == "false" ? JSON::Any.new(false) : JSON::Any.new(condition || "")
      entry = {
        "changed"         => JSON::Any.new(false),
        "skipped"         => JSON::Any.new(true),
        "skip_reason"     => JSON::Any.new("Conditional result was False"),
        "false_condition" => false_condition,
      } of String => JSON::Any
      append_loop_item_bindings(task, entry, item, idx)
      JSON::Any.new(entry)
    end

    # The looped include register: Ansible aggregates a looped task's register
    # into `{"changed": false, "failed": false, "msg": ..., "results":
    # [...], "skipped": ...}` (same shape family finish_looped_task builds
    # for ordinary looped tasks; an empty loop source gets the distinct "No
    # items in the list" shape). Live-verified vs 2.21.6 for all-success,
    # mixed skip, all-skipped and empty-loop includes. Iterations whose when:
    # RAISED contribute no entry (their failure shape is already registered by
    # swallow_when_error) and the caller skips this aggregate for such a
    # loop, leaving that failed registration standing.
    private def register_include_loop_aggregate(task : Task, host : Host, entries : Array(JSON::Any), empty_loop : Bool) : Nil
      register_name = task.register
      return if register_name.nil? || register_name.empty?
      return if task.is_static_import?

      aggregate = {} of String => JSON::Any
      if empty_loop
        aggregate["changed"] = JSON::Any.new(false)
        aggregate["skipped"] = JSON::Any.new(true)
        # 2.21's empty-loop aggregate carries BOTH reason keys with the same
        # text (live-verified vs 2.21.6), exactly like a module loop's own
        # empty aggregate (executor_loops.cr). The skipped_reason leaf is the
        # one value ansible-core tags with deprecate_value, so any later
        # templating operation that consumes it warns - see
        # ResultDisplay.emit_skipped_reason_deprecation.
        aggregate["skip_reason"] = JSON::Any.new("No items in the list")
        aggregate["skipped_reason"] = JSON::Any.new("No items in the list")
        Krikri::ResultDisplay.mark_deprecated_skipped_reason("No items in the list")
        aggregate["results"] = JSON::Any.new([] of JSON::Any)
      else
        all_skipped = entries.all? { |entry| entry.as_h["skipped"]?.try(&.as_bool) == true }
        aggregate["results"] = JSON::Any.new(entries)
        # `skipped` exports only when TRUE (UnifiedTaskResult's `result or
        # None`), so a completed or mixed loop carries no key at all -
        # 2.21.6 prints none (live-verified vs 2.21.6; the old `false` here
        # was a 2.19-era shape).
        aggregate["skipped"] = JSON::Any.new(true) if all_skipped
        aggregate["msg"] = JSON::Any.new(all_skipped ? "All items skipped" : "All items completed")
        aggregate["changed"] = JSON::Any.new(false)
      end
      ResultShape.normalize_registered!(aggregate, loop_results: true)
      register_result(host, register_name, JSON::Any.new(aggregate))
    end

    # A looped include whose per-item KEYWORD post-validation failed: real
    # prints one `failed: [host] (item=X) => {...}` line per item and then
    # books the looped task ONCE - failed=1, or ok+=1/ignored+=1 with a
    # single trailing `...ignoring` when it was caught (live-verified vs
    # 2.21.6, issue #1499). Booking after the loop (rather than per item)
    # is what keeps the recap and the `...ignoring` line in real's shape.
    private def book_include_loop_keyword_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      if resolve_failure_ignore_errors(task, nil, vars_context)
        @results[host.name]["ok"] += 1
        @results[host.name]["ignored"] += 1
        puts "...ignoring".colorize(:red)
      else
        @results[host.name]["failed"] += 1
        book_failure_halt(host)
      end
    end

    private def resolve_include_vars_path(task : Task, candidate : String) : String?
      return File.exists?(candidate) ? candidate : nil if candidate.starts_with?("/")

      roots = [] of String
      if vars_dir = task.role_vars_dir
        # Ansible's include_vars search stack (its "Searched in:" list,
        # issue #796) covers the role's vars/ dir, the role root, the
        # including file's own dir (+ its vars/) and the play dir - the
        # role's defaults/ is NOT in it: a defaults/secrets.yml must
        # leave a plain `include_vars: secrets.yml` failing, exactly
        # like ansible-playbook.
        roots << vars_dir
      end
      task.include_file_dir.try { |dir| roots << dir }
      # The ROLE ROOT itself - heytrav.influxdb's own tasks/debian.yml
      # does `include_vars: file: vars/debian.yml`, i.e. the path is
      # written role-relative ("<role>/vars/debian.yml"), not relative
      # to the vars/ dir or the including file's dir. Ansible's
      # include_vars first-found search covers the role root; this
      # engine's root list didn't and the include failed with "file
      # not found: vars/debian.yml" where ansible-playbook
      # succeeded.
      task.role_path.try { |role_dir| roots << role_dir }
      # The whole dependency chain, nearest first - Ansible's include_vars
      # search stack is Task.get_search_path() (Role.get_dep_chain), so a
      # role loaded as a meta dependency must also reach a vars file
      # shipped by the DECLARING role (live-verified vs 2.19.11: a file
      # present only in the declaring role's vars/ loads from inside the
      # dependency - issue #297).
      task.role_parent_paths.try(&.reverse.each do |path|
        roots << File.join(path, "vars")
        roots << path
      end)
      # A relative include_vars: path in a role's own top-level tasks/
      # main.yml (not reached via include_tasks:, so include_file_dir
      # above is nil) resolves against that file's own directory,
      # Ansible's usual "relative to the file it's written in" rule -
      # jnv.debian-backports's own `include_vars: "../defaults/{{
      # ansible_distribution }}.yml"` needs roles/<role>/tasks/ as a
      # root to reach roles/<role>/defaults/Ubuntu.yml via the literal
      # "../defaults/" it wrote. Without this, a role with no vars/ dir
      # at all (only defaults/, like this one) had no matching root
      # here whatsoever - role_vars_dir stays nil, include_file_dir
      # stays nil, leaving only the process's own irrelevant Dir.current.
      task.role_path.try { |role_dir| roots << File.join(role_dir, "tasks") }
      # The playbook dir itself - a play-level include_vars with a bare
      # relative path (`file: vars/m4-data.yml` in a play that lives in
      # testing/perf/) resolves against the playbook's own directory in
      # Ansible, but this engine's roots had no playbook-dir entry,
      # so the include failed with "file not found: vars/m4-data.yml"
      # whenever krikri-playbook ran from a different cwd (found live
      # via modules_data.yml).
      roots << @playbook_dir
      roots << Dir.current

      first_existing_include_vars(roots, candidate)
    end

    # Runs the block with an include_tasks: path VALUE registered as the
    # current templating site. ansible tags each YAML value with its own
    # defining position, so a top-level fact read reached from the path
    # prints the INJECT_FACTS_AS_VARS deprecation Origin'd there - the
    # free-form scalar, or the mapping form's file: value (live-verified vs
    # 2.21.6, shifteoops.apache_role's
    # `include_tasks: "setup-{{ ansible_os_family }}.yml"`, issue #1093).
    # This render never goes through #substitute_task_params, so without
    # the site the read stayed silent (the same gap include_vars: had,
    # issue #974).
    private def with_include_tasks_path_site(task : Task, & : -> T) : T forall T
      origin = if (pos = task.include_file_origin) && (path = task.source_file)
                 ErrorBlock.origin_context(File.expand_path(path), pos[0], pos[1])
               end
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, "include_tasks", task.include_file, origin: origin)
      begin
        yield
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # Parks the readings the current include statement's evaluation just
    # raised (see the holder's own comment in executor.cr) until its
    # verdict is known: a skipped include replays them at the skip line
    # instead (issue #974), a loading one drops them, and a resulting
    # failure replays them ahead of its error text.
    private def hold_include_statement_readings(host : Host) : Nil
      hold_include_statement_readings(host, ResultDisplay.take_deferred_fact_deprecations)
    end

    private def hold_include_statement_readings(host : Host, readings : Array(Proc(Nil))) : Nil
      return if readings.empty?
      (@include_statement_readings[host.name] ||= [] of Proc(Nil)).concat(readings)
    end

    # Shows what *host*'s include statement captured, at a display point
    # where real shows that statement's own result (every FAILURE of the
    # statement itself: role not found, missing tasks file, unconvertible
    # keyword, load error). A loading include never does - real's
    # "included:" path never displays a result's warnings - so the
    # success paths call #drop_include_statement_readings instead.
    private def replay_include_statement_readings(host : Host) : Nil
      readings = @include_statement_readings.delete(host.name)
      return unless readings
      ResultDisplay.replay_deferred_fact_deprecations(readings)
      readings.clear
    end

    # The same for every host of a batched failure display: one include
    # statement can fail for several hosts at once (a load error finding the
    # same missing role or removed module in the file they share), and real
    # shows each host's result with the readings ITS statement captured. A
    # block two hosts both captured still prints once - the run-wide
    # per-Origin dedupe in ResultDisplay.emit_or_defer_deprecation decides
    # that, not the number of hosts replayed here.
    private def replay_include_statement_readings(hosts : Array(Host)) : Nil
      hosts.each { |host| replay_include_statement_readings(host) }
    end

    private def drop_include_statement_readings(host : Host) : Nil
      @include_statement_readings.delete(host.name)
    end

    # Renders include_vars's own path argument (the free-form statement's
    # value, `file:` or `dir:`) with that argument registered as the current
    # templating site. ansible-core tags a top-level fact read reached from
    # the path with the path VALUE's own position - the same Origin a
    # finalized task param carries - and this render never goes through
    # #substitute_task_params, so without the site the read stayed silent
    # (nycrecords.nginx's `include_vars: "{{ ansible_os_family }}.yml"`,
    # issue #974; live-verified against 2.21.6 for all three key shapes).
    private def render_include_vars_path(substitutor : VarSubstitutor, task : Task, key : String?, text : String) : String
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, key, text) if key
      begin
        substitutor.scan_strict_include_vars_path(text, task.vars)
        substitutor.substitute(text, strict: true).strip
      ensure
        VarSubstitutor.pop_current_task_param if key
      end
    end

    # A DYNAMIC INCLUDE's own `when:` clause, evaluated with its deprecations
    # held back: ansible-core shows the warnings it captured for an include
    # only when the include is skipped or fails, never when it runs (see
    # ResultDisplay.begin_deferred_fact_deprecations, issue #974). A PASSING
    # verdict parks them on the host instead of dropping them - the include
    # statement can still FAIL further down (a role that resolves nowhere,
    # a missing tasks file, an unconvertible keyword), and that failure's
    # display shows them (issue #2352).
    private def evaluate_include_when_items(task : Task, vars_context : Hash(String, JSON::Any), host : Host) : Bool
      ResultDisplay.begin_deferred_fact_deprecations
      begin
        verdict = evaluate_when_items(task, vars_context, host)
        if verdict
          hold_include_statement_readings(host)
        else
          ResultDisplay.finish_deferred_fact_deprecations(flush: true)
        end
        verdict
      rescue ex
        # A clause that raised is a FAILED include: real still shows what it
        # captured before the failure.
        ResultDisplay.finish_deferred_fact_deprecations(flush: true)
        raise ex
      end
    end

    # #partition_by_when for a dynamic include, holding the batch's
    # conditional deprecations until its verdicts are known - they reach the
    # console at a skip line when any host skipped (see
    # ResultDisplay.begin_deferred_fact_deprecations), and at a host's
    # failure display otherwise (see hold_include_statement_readings), or
    # for one whose clause RAISED (partition_by_when flushes those itself,
    # at the failure display point).
    private def partition_include_by_when(task : Task, hosts : Array(Host), skip_conditions : Hash(String, String)) : {Array(Host), Array(Host)}
      ResultDisplay.begin_deferred_fact_deprecations
      begin
        run_hosts, skip_hosts = partition_by_when(task, hosts, skip_conditions: skip_conditions, flush_held_fact_deprecations: true)
        if skip_hosts.empty?
          # The whole batch's readings, parked on every host that runs. The
          # batch shares one evaluation buffer, so they cannot be split per
          # host any more than the skip branch above splits them; a
          # failure's replay prints them all and the run-wide per-Origin
          # dedupe keeps a later host's failure from repeating the block.
          readings = ResultDisplay.take_deferred_fact_deprecations
          run_hosts.each { |host| hold_include_statement_readings(host, readings) }
        else
          ResultDisplay.finish_deferred_fact_deprecations(flush: true)
        end
        {run_hosts, skip_hosts}
      rescue ex
        ResultDisplay.finish_deferred_fact_deprecations(flush: true)
        raise ex
      end
    end

    # Records the VarOrigin of every key a successfully loaded
    # include_vars: file defines (see @included_var_origins): real points
    # a name-template error inside such a value at the included file's
    # own value position (live-verified vs 2.19.11: an
    # `include_vars: iv.yml` value `ivv: "{{ undef_ivv }}"` reports
    # iv.yml:1:6). Best-effort - a key the source-map scan cannot locate
    # simply gets no origin, and the warning block for it is then
    # omitted (never mislabeled).
    private def record_include_var_origins(host : Host, path : String, loaded : Hash(String, JSON::Any)) : Nil
      origins = (@included_var_origins[host.name] ||= Hash(String, VarOrigin).new)
      VarOrigin.vars_file_origins(path, loaded.keys).each { |key, origin| origins[key] = origin }
    end

    # Ansible's include_vars action validates its own arguments at the
    # START of its run (the module's validate loop), before anything is
    # looked up: the first unknown key fails the task ("<key> is not a
    # valid option in include_vars"), then a file:-style key beside a
    # dir:-style key fails ("You are mixing file only and dir only
    # arguments, these are incompatible"), and with neither file nor dir
    # the null source_file reaches _find_needle - which warns on stderr
    # and fails with "Could not find file on the Ansible Controller. ...".
    # The first shapes are an AnsibleActionFail (fatal dump carries only
    # changed + the wrapped msg); the null-file one is the action's own
    # failed result (message + empty ansible_facts/
    # ansible_included_var_files).
    #
    # Split in the two stages real runs them in: its validation loop and
    # _set_args (stage one) precede _set_dir_defaults' own work and the
    # source-path handling (stage two), with the bare-string `ignore_files:`
    # deprecation falling BETWEEN them (see
    # #emit_include_vars_ignore_files_deprecation). Callers run both ONLY
    # after their `when:` verdict: real's strategy evaluates the conditional
    # before it ever invokes the action, so a `when:` that skips the task
    # (or raises) keeps every failure below from being reached at all
    # (issue #1232).
    #
    # Each returns the failure message plus whether it is the
    # AnsibleActionFail shape (true) or the action's own failed result
    # (false), or nil when the arguments are valid.
    private def include_vars_arg_stage_failure(task : Task) : {String, Bool}?
      if invalid = task.include_vars_invalid_arg
        return {"#{invalid} is not a valid option in include_vars", true}
      end
      if task.include_vars_mixed?
        return {"You are mixing file only and dir only arguments, these are incompatible", true}
      end
      # 2.20 turned a non-list `extensions:` into a hard failure - in
      # _set_args, ahead of _set_dir_defaults' ignore_files handling.
      if task.include_vars_extensions_type_error?
        return {"The 'extensions' option must be a list.", true}
      end
      nil
    end

    private def include_vars_source_stage_failure(task : Task, name_unhashable : String?) : {String, Bool}?
      # A truthy non-string file:/dir: crashes Ansible's own action plugin
      # where it uses the value as a path (include_vars.py's
      # _find_needle('vars', source_file) and _set_root_dir's
      # os.path.join), which is AFTER the validation loop above but
      # BEFORE the null-file warning/lookup below ever runs (a falsy
      # non-string lands there instead - see
      # include_vars_value_type_error). The file: crash is in the
      # dataloader now: since 2.21 `path_dwim_relative_stack` starts
      # with `source_root = source.split('/')[0]`, ahead of the
      # `source.startswith(...)` it used to reach (live-verified vs
      # 2.21.6).
      if type_name = task.include_vars_dir_type_error
        return {"join() argument must be str, bytes, or os.PathLike object, not '#{type_name}'", true}
      end
      if type_name = task.include_vars_file_type_error
        return {"'#{type_name}' object has no attribute 'split'", true}
      end
      unless task.include_vars_dir || task.include_vars_file
        # The dataloader's "null lookup value" warning rides the
        # result's own `warnings` key (printed by the result display,
        # suppressed under ignore_errors: - live-verified vs 2.19.11),
        # so it is NOT printed here.
        # Ansible's scope assignment (`scope[self.return_results_as_name] =
        # results`) happens AFTER _find_needle has already failed, so a
        # truthy unhashable `name:` supersedes the null-file failure
        # with the unhashable crash (see include_vars_name_shape).
        if unhashable = name_unhashable
          return {"unhashable type: '#{unhashable}'", true}
        end
        return {"include_vars: null file", false}
      end
      nil
    end

    # Both stages in one call, for the paths real runs back to back with
    # nothing in between (every non-dir: shape never reaches
    # _set_dir_defaults at all).
    private def include_vars_early_failure(task : Task, name_unhashable : String?) : {String, Bool}?
      include_vars_arg_stage_failure(task) || include_vars_source_stage_failure(task, name_unhashable)
    end

    # 2.20 deprecated (but still accepts) a bare-string `ignore_files:`;
    # the warning rides the console like every other deprecation, deduped
    # by the display. Real files it from _set_dir_defaults - AFTER the
    # args rendered (so an arg-read deprecation is filed first and the two
    # display in that order) and after _set_args's own checks, but BEFORE
    # _set_root_dir's directory work - and ONLY for a real dir: load (a
    # file: or null-source task never reaches _set_dir_defaults). Its
    # Origin block is the `ignore_files:` VALUE token with ansible's own
    # "Use a list of strings instead." help line (live-verified vs
    # 2.21.6).
    private def emit_include_vars_ignore_files_deprecation(task : Task) : Nil
      raw = task.include_vars_ignore_files.try(&.first?)
      origin = raw && ResultDisplay.param_value_origin(task.source_file, task.source_line, "ignore_files", raw)
      ResultDisplay.emit_include_vars_ignore_files_deprecation(origin)
    end

    # ansible-core warns on a loaded vars file's reserved top-level keys at
    # the VARS-APPLY point, never at load: the include_vars action's
    # register_host_variables queues PendingChanges that apply only when
    # the task SUCCEEDS, so the [WARNING] rides the success verdict - ahead
    # of a plain task's displayed deprecations, behind every loop item's -
    # and a failed task prints none at all (live-verified vs 2.21.6: a loop
    # whose later item fails prints no warning for an earlier item's loaded
    # file, and `failed_when: true` over a successful load suppresses it
    # too; issue #3003). The callers collect the loaded files' paths and
    # flush them at their verdicts; a failure path simply never flushes.
    #
    # What warns is the stored top-level NAME(S), exactly like the
    # set_host_variable walk real's strategy runs: a `name:`-scoped load
    # stores the whole file under that one key, so only the name: value can
    # warn (its own task position as Origin) and the file's reserved keys
    # stay silent (live-verified vs 2.21.6: `name: scoped` over a file with
    # a reserved `handlers:` key prints 0 warnings - real 0, this engine
    # used to print 1); an unscoped load warns per reserved file key, and a
    # truthy non-string `name:` (stored under a native key real's
    # warn_if_reserved never matches) warns nothing.
    private def warn_reserved_include_vars(task : Task, paths : Array(String), name_key : String?) : Nil
      if name_key
        if store_key = include_vars_store_key(task, name_key)
          PlaybookParser.warn_reserved_include_vars_name(task.source_file, task.source_line, store_key)
        end
        return
      end
      paths.each { |path| PlaybookParser.warn_reserved_toplevel_vars_file(path) }
    end

    private def execute_include_vars(task : Task, host : Host) : Nil
      # Real runs the whole task inside a DeferredWarningContext (executor/
      # task_executor.py's _execute), so every deprecation its controller-side
      # work raises - the INJECT_FACTS_AS_VARS read templating the file path -
      # rides the task's result and displays at the result's display point,
      # AFTER the success verdict's reserved-name [WARNING] block (issue
      # #3003: krikri printed the deprecation at read time, ahead of the
      # warning). Hold the plain-task reads in a capture window; the display
      # points (ResultDisplay.display_result, finish_single_task) and the
      # closing flush below replay them at the result's display point.
      # Looped shapes (loop:, with_first_found:) deliberately read at READ
      # time instead: real's _get_loop_items templates the source outside
      # any per-task context (issue #1421's placement), and each item's own
      # deprecations display at its item result - AHEAD of the aggregate's
      # apply-time warnings - which read-time emission keeps in order.
      capture_depth = ResultDisplay.task_deprecation_capture_depth
      ResultDisplay.begin_task_deprecation_capture
      begin
        vars_context = build_vars_context(task, host)
      rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
        # Same degrade-to-one-clean-failed-task shape as the include_
        # tasks/include_role paths' own build_vars_context rescues: the
        # include_vars: statement's own `vars:` block used an unknown
        # filter, Ansible fails just that task with "No filter
        # named 'X'." - via this file's own include_vars failure shape
        # (stats/halt/print, respecting ignore_errors:).
        finish_include_vars_failure(task, host, ex.message || "Failed to render task vars")
        return
      end

      # Ansible's include_vars action validates its own arguments only once
      # it RUNS, and the strategy's conditional stage runs first: a `when:`
      # that skips the task, or raises while being evaluated, wins over
      # every argument failure there is (issue #1232 - a typo'd `flie:`
      # beside a `when:` reading a `meta:` task's absent register reported
      # the argument error where real reported the conditional's raise).
      # Every path below therefore calls include_vars_early_failure only
      # after its when: verdict (or per item, for a loop).
      name_key, name_unhashable = include_vars_name_shape(task)
      # Loaded files whose reserved-name warning waits for the success
      # verdict (see #warn_reserved_include_vars).
      warn_paths = [] of String
      # The vars layer every successful load queues (real's PendingChanges),
      # committed to the host only at the task's success verdict and
      # dropped whole when it fails - plus each load's {path, loaded} pair
      # for the deferred origins (see #commit_include_vars_pending).
      pending_layer = Hash(String, JSON::Any).new
      pending_origins = [] of {String, Hash(String, JSON::Any)}

      # The dir: form (load every vars file in a directory) runs through
      # its own path below - before the loop machinery, which keys off
      # include_vars_file and would have nothing to substitute for a
      # dir:-mode task.
      if task.include_vars_dir
        execute_include_vars_dir(task, host, vars_context)
        return
      end

      # A real `loop:` (as opposed to with_first_found, handled below)
      # was previously ignored entirely here - include_vars: was
      # dispatched to this method before the generic loop-handling in
      # #execute_task ever ran (see the `return
      # execute_include_vars(task, host) if task.include_vars?` early
      # return there), so the task ran once with no `item` bound at
      # all. Any `vars:`/`when:` referencing `{{ item }}` (the
      # linux-system-roles.* "Set platform/version specific
      # variables" pattern: `include_vars: "{{ role_path }}/vars/{{
      # item }}"` looped over os_family/distribution/distribution_
      # major_version/distribution_version candidate filenames, each
      # gated by `when: __vars_file is file`) silently resolved `item`
      # as undefined and skipped every candidate - found live
      # benchmarking linux-system-roles.storage (round 159).
      # A TEMPLATED loop: (`loop: "{{ query('first_found', params) }}"` -
      # buluma.confluence's own style, the modern idiom Ansible
      # roles increasingly use in place of the with_first_found: keyword
      # below) isn't a literal YAML list, so task.loop_items is nil for
      # it - resolve_loop_template (the SAME general-purpose resolver
      # #execute_task's own loop handling uses) is the fallback. Without
      # this, a templated loop: fell all the way through to the single-
      # invocation path below with NO item ever bound, so `include_vars:
      # "{{ _loop_var }}"` (whatever the role names its loop_control:
      # loop_var:) always resolved to this engine's own "undefined"
      # sentinel regardless of what the template actually evaluated to.
      # Found live benchmarking buluma.confluence (round 165).
      #
      # resolve_loop_items_or_raise: round174 matrix scenario 12c - a
      # genuinely undefined loop: source must fail this include_vars:
      # task itself ("'the_var' is undefined"), not silently try to load
      # a file literally named "undefined" (the old bug: the engine's
      # own "undefined" sentinel string leaking through as a filename).
      #
      # The loop-source renders (here and the with_first_found: lookup
      # below) display at READ time in real: run()'s _get_loop_items
      # templates them before any _execute opens its own
      # DeferredWarningContext, so a fact read inside a literal item
      # prints immediately (issue #1421's placement). Close the task
      # capture before resolving; only the plain (loopless) task below
      # reopens one.
      ResultDisplay.flush_task_deprecation_capture_to_depth(capture_depth)
      begin
        # Loop-source resolution sees the alias-free snapshot (Ansible's own scoping - see #synthesize_legacy_ssh_aliases).
        loop_vars_context = loop_source_vars_context(task, host, vars_context)
        loop_items = resolve_loop_items_or_raise(task, host, loop_vars_context) do
          task.loop_items || resolve_loop_template(task, loop_vars_context) || resolve_loop_nested(task, loop_vars_context, host.name) || resolve_loop_together(task, loop_vars_context, host.name) || resolve_fileglob(task, host, loop_vars_context) || resolve_loop_lookup(task, loop_vars_context)
        end
      rescue ex : LoopTypeError | LoopLookupError
        # A loop source that IS defined but resolves to a non-list (or a
        # lookup term of the wrong type): real fails the include_vars:
        # task itself at keyword finalization with its own [ERROR] block
        # and a BARE registered msg, before any when: can shield it
        # (round 5410000, live-verified vs 2.19.11 for the task shape).
        # The ordinary single-task failure pipeline (emit here,
        # display/stats/halt via finish_single_task; the include_vars-
        # specific failure shape above stays for its own classes).
        emit_loop_source_error_block(task, ex)
        finish_single_task(task, host, loop_source_error_result(ex, task), vars_context: vars_context)
        return
      rescue ex : WhenEvaluationError
        finish_include_vars_failure(task, host, ex.message || "is undefined")
        return
      end

      if loop_items
        # Ansible reports a zero-item loop as a single `skipping:` line
        # (counted skipped=1), e.g. query('first_found', ..., skip: true)
        # with no candidate found (claranet.nodejs); at -v it carries the
        # module-keyed empty-loop dump like any other task.
        if loop_items.empty?
          puts Krikri::Oneline.skip_line(host.name,
            Krikri::ResultDisplay.skip_line_suffix_empty_loop(
              no_log: skipped_no_log?(task, vars_context))).colorize(:cyan)
          @results[host.name]["skipped"] += 1
          # An empty loop still registers - real's strategy records the same
          # "No items in the list" aggregate for ANY zero-item loop. Without
          # it pacifica.ansible_pacifica's own `register: vars_result` (a
          # loop over the empty `pacifica_enabled_services`) left
          # vars_result entirely unset, so the next `set_fact` reading
          # `vars_result.results` failed as undefined where real succeeds
          # (issue #2115).
          register_include_vars_empty_loop(task, host)
          return
        end

        executed = false
        failed = false
        any_changed = false
        # `register:` on a looped include_vars: (pacifica.ansible_pacifica's
        # own `register: vars_result` + `loop: "{{
        # pacifica_enabled_services }}"`, then `vars_result.results |
        # items2dict(key_name='item', value_name='ansible_facts')`) was
        # never populated at all - this whole loop body had no register
        # handling, so `vars_result` stayed entirely unset and any later
        # reference raised "'vars_result.results' is undefined". Each
        # entry is real's own per-item result (see #include_vars_item_entry:
        # `ansible_facts:` holding the loaded vars, `changed: false` -
        # include_vars never mutates remote state - the load's
        # `ansible_included_var_files`, and the loop bindings), stacked
        # into the field-led order the aggregate's ResultShape
        # normalization applies. A when:-skipped item still isn't
        # appended, a narrower gap than the fully generic looped-module
        # path (real carries it with its skip_reason/false_condition).
        item_results = [] of JSON::Any
        unsafe_items = loop_items_derive_from_unsafe_data?(task, host.name)
        warn_loop_var_collision(task, vars_context, loop_items)
        # Unsafe-derived items are already rendered data - the pass below
        # would be their second render, so it is skipped and the values are
        # marked instead (see loop_items_derive_from_unsafe_data?).
        # The item render is part of loop-SOURCE resolution, so a top-level
        # fact read inside a literal item (`with_items:` holding
        # `- "{{ ansible_<fact> }}.yml"`) deprecates at that source ELEMENT -
        # the site the general looped-task path registers around its own
        # item renders. Without it the read had no placeable Origin and the
        # INJECT_FACTS_AS_VARS block real prints vanished (issue #1421:
        # mahdi22.puppet_agent's looped `include_vars:` printed none, while
        # real prints one here and a second at the next task's when:).
        rendered_items = if unsafe_items
                           loop_items
                         else
                           with_loop_source_site(task) do
                             VarSubstitutor.with_preparing_loop_source_container(task.loop_template, loop_vars_context, host.name) do
                               loop_items.map { |item| deep_render_item(item, loop_vars_context, host.name, strict: false) }
                             end
                           end
                         end
        mark_unsafe_loop_items(rendered_items) if unsafe_items
        rendered_items = flatten_with_items_one_level(rendered_items) if task.loop_items_needs_flatten?
        rendered_items.each_with_index do |item, loop_index|
          item_context = vars_context.dup
          # loop_control: { loop_var: some_name } REPLACES "item" -
          # ansible-core binds the item ONLY under the custom name
          # (`item | default('x')` reads unset alongside a loop_var;
          # live-verified against 2.19.11). buluma.confluence's own
          # `loop_control: { loop_var: _loop_var }` needs `_loop_var`
          # bound for its own `include_vars: "{{ _loop_var }}"` to
          # resolve at all (round165).
          if lv = task.loop_var
            item_context[lv] = item
          else
            item_context["item"] = item
          end
          item_context["ansible_loop_var"] = JSON::Any.new(task.loop_var || "item")
          if index_var = task.index_var
            item_context[index_var] = JSON::Any.new(loop_index.to_i64)
            item_context["ansible_index_var"] = JSON::Any.new(index_var)
          end
          item_context["ansible_loop"] = ansible_loop_vars(rendered_items, loop_index) if task.loop_extended?
          # task.vars (e.g. `__vars_file: "{{ role_path }}/vars/{{ item
          # }}"`) is stored unrendered in vars_context - it must be
          # re-rendered against THIS item before when: (which reads it
          # as a bare variable, not a "{{ }}" expression) can see the
          # real path, matching execute_looped_task's own identical
          # per-iteration re-render.
          task.vars.each { |key, raw_value| item_context[key] = raw_value unless key == "item" }
          render_task_vars(task, item_context, host.name)
          # item_display (Ansible's own compact JSON-ish display, e.g.
          # {"changed":false,"item":"ungrouped",...}), not raw
          # JSON::Any#to_s - found via ipr-cnrs.nftables's own looped
          # include_vars: task, whose "skipping: ... => (item=...)"
          # line leaked Crystal's own JSON::Any(...)-wrapped inspect
          # text (`{"changed" => JSON::Any(false), ...}`) instead of a
          # clean value, unlike every other looped-task display in this
          # codebase (which already goes through this same helper).
          item_label = item_display(item)
          begin
            next unless when_passes?(task, item_context, host, item_label: item_label, defer_stats: true, item: item)
          rescue ex : WhenEvaluationError
            delegate_target = delegate_display_target(task, host, item_context)
            failed_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
            puts "failed: [#{failed_host_label}] => (item=#{item_label})".colorize(:red)
            puts "  Message: #{ex.message}".colorize(:red)
            failed = true
            next
          end

          # Real post-validates the task's boolean keywords per ITEM, before
          # include_vars reads anything, so an unconvertible become:/
          # run_once:/check_mode:/diff: fails each item the loop reaches
          # (live-verified vs 2.21.6: two identical items share one [ERROR]
          # block via ansible's own block dedupe, and the register gets one
          # result per item - issue #1505).
          if result = include_keyword_failure(task, host, item_context)
            finish_single_task(task, host, result, vars_context: item_context,
              item_label: item_label, loop_item: item, loop_var_name: task.loop_var,
              delegate_target: delegate_display_target(task, host, item_context),
              defer_stats: true, loop_index_var: task.index_var, loop_index: loop_index)
            failed = true
            item_results << include_vars_item_entry(result, task, item, loop_index)
            next
          end

          if early = include_vars_early_failure(task, name_unhashable)
            message, arg_level = early
            unless arg_level
              # The null-file lookup is the action's own failure result
              # (message + empty ansible_facts), whose display shape
              # display_include_vars_failure already owns.
              finish_include_vars_failure(task, host, message)
              return
            end
            item_results << include_vars_item_entry(
              display_include_vars_item_arg_failure(task, host, item_context, item, item_label, message, loop_index),
              task, item, loop_index)
            failed = true
            next
          end

          substitutor = VarSubstitutor.new(vars: item_context, host_name: host.name)
          candidate = begin
            render_include_vars_path(substitutor, task, task.include_vars_origin_key, task.include_vars_file || "")
          rescue ex : UndefinedVariableError | FirstFoundLookupError
            # Ansible templates include_vars's own path strictly
            # (verified live against 2.19.4: `include_vars: "{{ users }}"`
            # with no `users` anywhere fails THIS task - "Error while
            # resolving value for '_raw_params': 'users' is undefined",
            # rc=2) - it never renders the path to a literal "undefined"
            # and then reports "file not found: undefined". Same cause-text
            # convention as every other module's undefined-arg failure
            # (see prepare_batch_step's own finalization rescue).
            delegate_target = delegate_display_target(task, host, item_context)
            failed_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
            puts "failed: [#{failed_host_label}] => (item=#{item_label})".colorize(:red)
            puts "  Message: #{ex.message}".colorize(:red)
            failed = true
            item_results << JSON::Any.new({"item" => item, "changed" => JSON::Any.new(false), "failed" => JSON::Any.new(true), "ansible_facts" => include_vars_failure_facts(name_key)} of String => JSON::Any)
            next
          end
          # Ansible's scope assignment crashes on a truthy unhashable `name:`
          # after the per-item path lookup, superseding every file error
          # (see include_vars_name_shape); the whole task fails at the
          # first item whose path resolved.
          if unhashable = name_unhashable
            finish_include_vars_arg_failure(task, host, "unhashable type: '#{unhashable}'")
            return
          end
          path = resolve_include_vars_path(task, candidate)

          unless path
            falsy_candidate = include_vars_falsy_native?(substitutor, task.include_vars_file || "")
            # A missing per-item file fails THAT item the way every action
            # failure reads in real's loop output: the [ERROR] block over
            # the task's own source position, then the failed dump
            # (live-verified vs 2.19.11, issue #264) - not a one-line
            # status + Message pair.
            result = display_include_vars_item_failure(task, host, item_context, item, item_label, "include_vars: #{falsy_candidate ? "falsy " : ""}file not found: #{candidate}", loop_index)
            unless Krikri.result_failed_flag(result)
              executed = true
            else
              failed = true
            end
            any_changed = true if Krikri.result_changed_flag(result)
            item_results << include_vars_item_entry(result, task, item, loop_index)
            next
          end

          loaded = begin
            RoleLoader.load_include_vars_file(path)
          rescue ex : RoleLoader::VarsFileNotDictError
            result = display_include_vars_item_failure(task, host, item_context, item, item_label, "include_vars: not a dictionary: #{ex.message}", loop_index)
            unless Krikri.result_failed_flag(result)
              executed = true
            else
              failed = true
            end
            any_changed = true if Krikri.result_changed_flag(result)
            item_results << include_vars_item_entry(result, task, item, loop_index)
            next
          rescue ex
            # A file that exists but fails to parse is the same per-item
            # action-failure shape as the missing file above - the same
            # two failure classes the non-looped display treats alike.
            result = display_include_vars_item_failure(task, host, item_context, item, item_label, include_vars_parse_failure_message(path, ex), loop_index)
            unless Krikri.result_failed_flag(result)
              executed = true
            else
              failed = true
            end
            any_changed = true if Krikri.result_changed_flag(result)
            item_results << include_vars_item_entry(result, task, item, loop_index)
            next
          end
          # The reserved-name warning waits for the aggregate's success
          # verdict (see #warn_reserved_include_vars).
          warn_paths << path
          # The origins map keys off the FILE's own keys (pre hash-behaviour
          # merge - a merge can fold in an existing name var's keys, whose
          # values carry their own earlier origins).
          pending_origins << {path, loaded}
          item_behaviour = task.include_vars_hash_behaviour.try { |raw| substitutor.substitute(raw, strict: true).strip }
          loaded = include_vars_apply_hash_behaviour(item_behaviour, item_context, name_key, loaded)

          # Real queues each item's load as a PendingChanges layer: the
          # strategy drops the WHOLE aggregate's layers when any item ends
          # failed, but TaskContext.update_task_vars reflects each one into
          # task vars as the loop runs - so a later item sees an earlier
          # item's load even past a failed one (live-verified vs 2.21.6).
          item_layer = include_vars_pending_layer(task, name_key, loaded)
          item_layer.each { |key, value| item_context[key] = value }
          pending_layer.merge!(item_layer)
          pending_origins << {path, loaded}
          vars_context = item_context

          # The item's own changed_when:/failed_when: verdict over its load
          # (the layer is in item_context by now, exactly like real's
          # task_vars update before the clauses run). A raising/True clause
          # fails THIS item like any looped task result: the [ERROR] block
          # and that item's `failed: [host] (item=X) => {json}` line come
          # off the standard display path (block deferred to just before
          # the item's own line).
          result = apply_changed_failed_when(task, include_vars_success_result(name_key, loaded, [path]), item_context, host, defer_block: true)
          if Krikri.result_changed_flag(result)
            any_changed = true
          end
          if Krikri.result_failed_flag(result)
            failed = true
          else
            executed = true
          end
          display_include_vars_verdict(task, host, result, item_context, item_label: item_label,
            loop_item: item, delegate_target: delegate_display_target(task, host, item_context),
            loop_index: loop_index)
          item_results << include_vars_item_entry(result, task, item, loop_index)
        end

        if register_name = task.register
          unless register_name.empty?
            # Real's build_loop_result aggregate: the changed/failed
            # bools, the outcome msg ("One or more items failed" / "All
            # items completed" / "All items skipped"), every item's own
            # entry in `results`, and `skipped: true` only when nothing
            # ran - stacked into the field-led registered order by
            # ResultShape, the same normalization finish_looped_task
            # applies (the aggregate here bypasses register_result like
            # that one; live-verified vs 2.21.6).
            aggregate = Hash(String, JSON::Any).new
            aggregate["changed"] = JSON::Any.new(any_changed)
            aggregate["failed"] = JSON::Any.new(failed)
            aggregate["skipped"] = JSON::Any.new(true) if !failed && !executed
            aggregate["msg"] = JSON::Any.new(if failed
              "One or more items failed"
            else
              executed ? "All items completed" : "All items skipped"
            end)
            aggregate["results"] = JSON::Any.new(item_results)
            ResultShape.normalize_registered!(aggregate, loop_results: true)
            store_registered_var(host, register_name, JSON::Any.new(aggregate))
            @hv_generation += 1
          end
        end

        if failed
          # Same ignore_errors: gap as finish_include_vars_failure's own
          # fix - a looped include_vars: (with_first_found:/loop:) that
          # fails on one of its items must count as ok+ignored under
          # ignore_errors:, not failed, matching Ansible. The single
          # trailing `...ignoring` is the aggregate's own (real prints it
          # at v2_runner_on_failed, after every item line - the per-item
          # displays never carry one; live-verified vs 2.21.6).
          if task.ignore_errors?
            @results[host.name]["ok"] += 1
            @results[host.name]["ignored"] += 1
            @results[host.name]["changed"] += 1 if any_changed
            puts "...ignoring".colorize(:red)
          else
            @results[host.name]["failed"] += 1
            book_failure_halt(host)
          end
        elsif executed
          # Real applies the empty cacheable-fact layer each successful
          # item registers, and none at all when the loop's aggregate
          # failed - its strategy walks the layers only on a success
          # verdict, `ignore_errors:` included (live-verified vs 2.21.6,
          # issue #2840). This branch is the success verdict: the whole
          # task's queued vars layer commits here and nowhere else (real's
          # PendingChanges drop it when any item failed, taking earlier
          # items' loads with it - see #commit_include_vars_pending), and
          # the loaded files' reserved-name warnings print behind every
          # deprecation block the items displayed (see
          # #warn_reserved_include_vars).
          commit_include_vars_pending(host, task, pending_layer, pending_origins, name_key)
          warn_reserved_include_vars(task, warn_paths, name_key)
          write_empty_cacheable_fact_layer(host, task)
          @results[host.name]["ok"] += 1
          @results[host.name]["changed"] += 1 if any_changed
        else
          # Every item was skipped by its own when: - real prints the
          # per-item `skipping: => (item=...)` lines above and then one
          # bare trailing `skipping: [host]` line, booked as one skipped
          # (same shape as the looped-task path's executed_count == 0
          # branch). linux-system-roles.storage's set_vars.yml hits this
          # when none of its four candidate vars files exist.
          puts Krikri::Oneline.skip_line(host.name, Krikri::ResultDisplay.skip_line_suffix_all_skipped(no_log: skipped_no_log?(task, vars_context))).colorize(:cyan)
          @results[host.name]["skipped"] += 1
        end
        return
      end

      # Ansible resolves the with_first_found: lookup BEFORE the task's
      # when: is ever evaluated - the loop keyword's lookup is task
      # finalization, the conditional only sees each candidate it produced
      # (live-verified vs 2.19.11 with a minimal repro, issue #256). That
      # order encodes all of the bug's observed consequences: a
      # no-candidate list FAILS the task even when when: is false (real's
      # run() only ever defers AnsibleUndefinedVariable out of the loop
      # source; a lookup failure propagates straight to a fatal), and a
      # when:-false verdict over a found candidate skips as the
      # single-item loop it really is - see the item label below.
      #
      # The one deferred shape (real's exact `except
      # AnsibleUndefinedVariable: items = None; self._loop_eval_error`
      # bookkeeping): an UNDEFINED reference inside the keyword's own
      # value (the strict scalar string form) is SAVED and only raised
      # after a when: that survives the conditional, leaving a clean
      # False to skip the itemless way - same precedence rule
      # resolve_loop_items_or_raise already encodes for general loop:
      # sources (round 701114/821007 cases A/B).
      deferred_undef_error : UndefinedVariableError? = nil
      items = begin
        # The candidate list IS the loop source, so its renders carry the
        # loop-source Origin a top-level fact read inside them deprecates
        # at (see TaskExecutor#with_loop_source_site).
        with_loop_source_site(task) { resolve_first_found(task, host, vars_context) }
      rescue ex : LoopLookupError
        # with_first_found: exhaustion is the with_<lookup>: machinery's
        # own lookup failure - real prints the bodyless [ERROR] block
        # (Origin: <unknown> + invoke_lookup()) and the bare-msg fatal
        # for it on include_vars: too (live-verified vs 2.19.11, issue
        # #12), not the arg-finalization wrapper the generic include_vars
        # failure shape below builds. Same emit + standard failure
        # pipeline the loop funnels use.
        emit_loop_source_error_block(task, ex)
        finish_single_task(task, host, loop_source_error_result(ex, task), vars_context: vars_context)
        return
      rescue ex : FirstFoundLookupError
        finish_include_vars_failure(task, host, ex.message || "is undefined")
        return
      rescue ex : UndefinedVariableError
        deferred_undef_error = ex
        nil
      end

      if items
        if items.empty?
          # Ansible's first_found lookup plugin defaults `skip:` to
          # false - with no candidate found, it raises ("The lookup
          # plugin 'first_found' failed: No file was found when using
          # first_found.") and the task FAILS, it does not silently skip.
          # `skip: true` (parsed into loop_first_found_skip) is the only
          # thing that makes Ansible tolerate a miss. Found live
          # benchmarking robertdebock.release on Rocky 9.6: no `CentOS-9.
          # yml`/`Rocky-9.yml` vars file exists in the role at all -
          # ansible-playbook correctly fails at "load release_packages";
          # this previously always skipped instead, silently continuing
          # past a role whose OS-specific package list was never loaded.
          if task.loop_first_found_skip?
            puts Krikri::Oneline.skip_line(host.name).colorize(:cyan)
            @results[host.name]["skipped"] += 1
          else
            finish_include_vars_failure(task, host,
              "The lookup plugin 'first_found' failed: No file was found when using first_found.")
          end
          return
        end
        vars_context["item"] = items.first unless task.loop_var
        # loop_control: { loop_var: some_name } REPLACES "item" -
        # ansible-core binds the item ONLY under the custom name (live-
        # verified against 2.19.11). This dedicated with_first_found:
        # path previously only ever bound "item"; arillso.*'s
        # own `include_vars: '{{ loop_vars }}'` with `loop_control:
        # loop_var: loop_vars` needs `loop_vars` bound to resolve at
        # all - without this it stayed undefined regardless of which
        # candidate file first_found actually matched, failing
        # "include_vars: file not found: undefined" on literally every
        # role sharing this idiom.
        if lv = task.loop_var
          vars_context[lv] = items.first
        end
      end

      # The empty-match case above returned, so a surviving items list
      # carries the found candidate; the plain no-with_first_found path
      # keeps both nil and gets when_passes?'s own itemless skip exactly
      # as before. Ansible puts the found candidate on every result line
      # of a with_first_found: task (`ok:`/`skipping: => (item=...)`)
      # because it is the loop item, so both verdicts below carry it.
      first_found_item = items.try(&.first?)
      first_found_item_label = first_found_item ? item_display(first_found_item) : nil
      # Everything from the conditional on is this one result's own
      # controller-side work (real's _execute): reopen the capture the
      # loop-source phase closed, so the clause's and the path template's
      # fact reads replay at this result's display point - AFTER the load's
      # reserved-name warnings (issue #3003). A with_first_found: task is a
      # ONE-ITEM LOOP in real, whose deprecations display at the item's
      # result - ahead of the apply-time warnings - so it keeps the
      # loop-source phase's read-time display instead (live-verified vs
      # 2.21.6).
      ResultDisplay.begin_task_deprecation_capture if first_found_item.nil?
      begin
        when_verdict = when_passes?(task, vars_context, host,
          item_label: first_found_item_label,
          # defer_stats: the skipped increment belongs to this call site -
          # one per-task entry, the loop finisher's own bookkeeping - so
          # the per-item line when_passes? prints must not count a second
          # one.
          defer_stats: first_found_item_label != nil,
          item: first_found_item)
        unless when_verdict
          if first_found_item_label
            # The bare trailing line real's loop finisher closes an
            # all-items-skipped loop with (All items skipped at -v,
            # live-verified vs 2.19.11); the per-item `skipping: =>
            # (item=...)` line printed above came from when_passes?
            # itself.
            @results[host.name]["skipped"] += 1
            puts Krikri::Oneline.skip_line(host.name,
              Krikri::ResultDisplay.skip_line_suffix_all_skipped(changed: !debug_module?(task), no_log: skipped_no_log?(task, vars_context))).colorize(:cyan)
          end
          return
        end
      rescue ex : WhenEvaluationError
        # The deferred loop error takes precedence over the conditional's
        # own failure: real's conditional stage re-raises _loop_eval_error
        # there (the conditional's own message is shown only at -v), the
        # same precedence resolve_loop_items_or_raise's case B encodes.
        if deferred = deferred_undef_error
          finish_include_vars_failure(task, host, deferred.message || "is undefined")
          return
        end
        swallow_when_error(task, host, ex)
        return
      end
      # Only a False when: stops real from raising the saved loop error -
      # a passing verdict reaches the raise.
      if deferred = deferred_undef_error
        finish_include_vars_failure(task, host, deferred.message || "is undefined")
        return
      end

      # The conditional has passed, so real now runs the action and hits
      # its own argument validation / null-file lookup. Its task keywords
      # are post-validated before any of that, so an unconvertible
      # run_once:/check_mode:/diff:/become: fails the include_vars:
      # statement first (live-verified vs 2.21.6, issue #1467).
      if result = include_keyword_failure(task, host, vars_context)
        finish_single_task(task, host, result, vars_context: vars_context,
          delegate_target: delegate_display_target(task, host, vars_context))
        return
      end
      if early = include_vars_early_failure(task, name_unhashable)
        message, arg_level = early
        if arg_level
          finish_include_vars_arg_failure(task, host, message)
        else
          finish_include_vars_failure(task, host, message)
        end
        return
      end

      # The file may be chosen by with_first_found (exposed as `item`) or
      # given directly; either way it is templated.
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      # Free-form `include_vars: "{{ ... }}"` is Ansible's _raw_params, and
      # mod_args hands the action whatever the template resolved to - not
      # necessarily text. _set_args then calls `.rstrip('\n')` on the value
      # when it is truthy and leaves a falsy one untouched, so a non-string
      # reaches the path code and crashes it (see
      # include_vars_free_form_type_crash). 5u623l20.pgsql hits this on any
      # distribution it ships no vars/ file for: its
      # `lookup('first_found', ..., skip=true)` resolves to an empty tagged
      # list, which real fails in os.path.join (issue #1085); krikri
      # stringified it and searched for a file literally named "[]".
      if crash = include_vars_free_form_type_crash(substitutor, task)
        finish_include_vars_arg_failure(task, host, crash)
        return
      end
      candidate = begin
        render_include_vars_path(substitutor, task, task.include_vars_origin_key, task.include_vars_file || "")
      rescue ex : UndefinedVariableError | FirstFoundLookupError
        # Ansible fails the include_vars task ITSELF when its path
        # template references an undefined variable ("Error while resolving
        # value for '_raw_params': 'users' is undefined", rc=2 - verified
        # live against 2.19.4 with a minimal repro), it does not render the
        # path to the literal text "undefined" and fail with "file not
        # found: undefined" (the old behavior, gantsign.oh-my-zsh round
        # 192's cosmetic-differences entry). Cause text only -
        # Ansible's own "Finalization of task args ... failed: Error while
        # resolving value for '_raw_params':" wrapper is the same 2.19
        # presentation layer every other module's undefined-arg failure
        # already drops (see prepare_batch_step's identical rescue).
        finish_include_vars_failure(task, host, ex.message || "is undefined")
        return
      end
      # Ansible's scope assignment crashes on a truthy unhashable `name:`
      # after _find_needle has run, superseding every file error (see
      # include_vars_name_shape).
      if unhashable = name_unhashable
        finish_include_vars_arg_failure(task, host, "unhashable type: '#{unhashable}'")
        return
      end
      path = resolve_include_vars_path(task, candidate)

      unless path
        falsy_candidate = include_vars_falsy_native?(substitutor, task.include_vars_file || "")
        display_include_vars_load_failure(task, host, vars_context,
          "include_vars: #{falsy_candidate ? "falsy " : ""}file not found: #{candidate}",
          first_found_item, first_found_item_label)
        return
      end

      loaded = begin
        RoleLoader.load_include_vars_file(path)
      rescue ex : RoleLoader::VarsFileNotDictError
        display_include_vars_load_failure(task, host, vars_context,
          "include_vars: not a dictionary: #{ex.message}",
          first_found_item, first_found_item_label)
        return
      rescue ex
        display_include_vars_load_failure(task, host, vars_context,
          include_vars_parse_failure_message(path, ex),
          first_found_item, first_found_item_label)
        return
      end
      # The reserved-name warning waits for the success verdict (see
      # #warn_reserved_include_vars).
      warn_paths << path
      # The origins map keys off the FILE's own keys (pre hash-behaviour
      # merge - a merge can fold in an existing name var's keys, whose
      # values carry their own earlier origins).
      pending_origins = [{path, loaded}] of {String, Hash(String, JSON::Any)}
      behaviour = task.include_vars_hash_behaviour.try { |raw| substitutor.substitute(raw, strict: true).strip }
      loaded = include_vars_apply_hash_behaviour(behaviour, vars_context, name_key, loaded)

      # The task's changed_when:/failed_when: verdict runs over the load
      # itself - real reflects the queued layer into task_vars before it
      # evaluates the clauses, so `failed_when: foo == 1` sees the
      # just-loaded keys (live-verified vs 2.21.6). A raising/True clause
      # turns this into an ordinary failed task result: the load's queued
      # vars then never reach the host, no reserved-name warning prints
      # and no cacheable-fact layer applies (real's PendingChanges - see
      # #commit_include_vars_pending), while `failed_when: false` over a
      # successful load keeps everything like any ok result.
      result = apply_changed_failed_when(task, include_vars_success_result(name_key, loaded, [path]), vars_context, host)
      failed = Krikri.result_failed_flag(result)
      unless failed
        commit_include_vars_pending(host, task, include_vars_pending_layer(task, name_key, loaded),
          pending_origins, name_key)
        # include_vars books its result itself (never through
        # merge_ansible_facts), so its empty cacheable-fact layer - real's
        # action plugin always registers one - is applied here, at the
        # success verdict (issue #2840). The loaded file's reserved-name
        # warning prints at the same verdict - ahead of this result's
        # displayed deprecations (see #warn_reserved_include_vars).
        warn_reserved_include_vars(task, warn_paths, name_key)
        write_empty_cacheable_fact_layer(host, task)
      end

      # A non-looped `include_vars: ... register: some_var` registers the
      # action's own result dict (changed/failed/ansible_facts plus the
      # load's ansible_included_var_files, and the changed_when:/
      # failed_when: verdicts) - real's field-led registered shape, which
      # register_result's normalization builds (live-verified vs 2.21.6:
      # `{changed, failed, ansible_facts, [exception], msg,
      # [changed_when_result], [failed_when_result],
      # ansible_included_var_files}`).
      if register_name = task.register
        register_result(host, register_name, result) unless register_name.empty?
      end

      # A delegated include_vars: still prints the `-> delegate` label on
      # its ok line (CallbackBase.host_label reads the task keyword even
      # though the action itself ran controller-side). with_first_found:
      # is a ONE-ITEM LOOP in real, so its verdict prints as that item's
      # own line (`ok: [host] => (item=X)` / `failed: [host] (item=X) =>
      # {...}`) and the trailing `...ignoring` is the aggregate's own -
      # display_result prints it only for a non-item result.
      delegate_target = delegate_display_target(task, host, vars_context)
      display_include_vars_verdict(task, host, result, vars_context,
        item_label: first_found_item_label, loop_item: first_found_item,
        delegate_target: delegate_target,
        ignore_errors: task.ignore_errors? && first_found_item_label.nil?,
        loop_index: first_found_item ? 0 : nil)
      if failed
        puts "...ignoring".colorize(:red) if task.ignore_errors? && first_found_item_label
        include_vars_failure_stats(task, host, result)
      else
        @results[host.name]["ok"] += 1
        @results[host.name]["changed"] += 1 if Krikri.result_changed_flag(result)
      end
    ensure
      # Close whatever result window is still open (the plain task's, or
      # the dir: task's) - the display points above already consumed theirs.
      # With no window open (every looped shape) this is a no-op.
      ResultDisplay.flush_task_deprecation_capture_to_depth(capture_depth)
    end

    # include_vars: with `dir:` - Ansible's directory form
    # (the Ansible module, verified live against
    # 2.19.4): loads every vars file under the directory, walking
    # subdirectories recursively by default (depth: 0 means UNLIMITED
    # levels - depth: 1 means top-level files only, each further level
    # adds one). Files load in sorted order (dirs traversed in sorted
    # path order), later files overriding earlier duplicate keys;
    # files_matching is a regex searched against the basename,
    # ignore_files is a list of regexes matched end-anchored against the
    # basename, and a file whose extension isn't in `extensions:` (the
    # default yaml/yml/json) FAILS the task unless
    # ignore_unknown_extensions: is true (Ansible's default -
    # verified live: unknown extensions are a hard task failure, the
    # module's guard for skipping the role's own vars/main.yml is dead
    # code, so that file loads like any other). Same name:/register:
    # result shapes as the file: form above.
    private def execute_include_vars_dir(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      begin
        return unless when_passes?(task, vars_context, host)
      rescue ex : WhenEvaluationError
        swallow_when_error(task, host, ex)
        return
      end

      # The conditional has passed, so real now runs the action and hits
      # its own argument validation (see include_vars_arg_stage_failure) -
      # after post-validating the task's own boolean keywords (issue #1467).
      if result = include_keyword_failure(task, host, vars_context)
        finish_single_task(task, host, result, vars_context: vars_context,
          delegate_target: delegate_display_target(task, host, vars_context))
        return
      end
      if early = include_vars_arg_stage_failure(task)
        message, _arg_level = early
        finish_include_vars_arg_failure(task, host, message)
        return
      end

      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      raw_dir = task.include_vars_dir || ""
      candidate = begin
        render_include_vars_path(substitutor, task, task.include_vars_origin_key, raw_dir)
      rescue ex : UndefinedVariableError
        finish_include_vars_failure(task, host, ex.message || "is undefined")
        return
      end
      # Real's _set_dir_defaults files the bare-string `ignore_files:`
      # deprecation AFTER the args rendered (the INJECT_FACTS_AS_VARS block
      # above is filed first and the two display in that order) and after
      # _set_args's own checks, but before _set_root_dir's directory work
      # (see #emit_include_vars_ignore_files_deprecation).
      emit_include_vars_ignore_files_deprecation(task) if task.include_vars_ignore_files_string_deprecated?
      if early = include_vars_source_stage_failure(task, nil)
        message, _arg_level = early
        finish_include_vars_arg_failure(task, host, message)
        return
      end
      name_key, name_unhashable = include_vars_name_shape(task)
      # Ansible's scope assignment crashes on a truthy unhashable `name:`
      # after the directory checks, superseding every dir error (see
      # include_vars_name_shape).
      if unhashable = name_unhashable
        finish_include_vars_arg_failure(task, host, "unhashable type: '#{unhashable}'")
        return
      end

      dir = resolve_include_vars_dir_path(task, candidate)
      unless dir
        finish_include_vars_failure(task, host, "#{include_vars_dir_error_path(task, candidate)} directory does not exist")
        return
      end
      unless File.directory?(dir)
        finish_include_vars_failure(task, host, "#{dir} is not a directory")
        return
      end

      depth = 0
      if raw_depth = task.include_vars_depth
        depth_str = substitutor.substitute(raw_depth, strict: true).strip
        depth = depth_str.to_i?
        unless depth
          finish_include_vars_failure(task, host, "include_vars: invalid depth: #{depth_str}")
          return
        end
      end

      extensions = (task.include_vars_extensions || ["yaml", "yml", "json"]).map do |raw_ext|
        substitutor.substitute(raw_ext, strict: true).strip
      end

      files_matching = nil
      if raw_matching = task.include_vars_files_matching
        rendered = substitutor.substitute(raw_matching, strict: true).strip
        begin
          files_matching = Regex.new(rendered)
        rescue ArgumentError
          finish_include_vars_failure(task, host, "Invalid regular expression: #{rendered}")
          return
        end
      end

      ignore_patterns = (task.include_vars_ignore_files || [] of String).map do |raw_pattern|
        rendered = substitutor.substitute(raw_pattern, strict: true).strip
        begin
          Regex.new(rendered + "$")
        rescue ArgumentError
          finish_include_vars_failure(task, host, "Invalid regular expression: #{rendered}")
          return
        end
      end

      combined = Hash(String, JSON::Any).new
      included = [] of String
      if failure = load_include_vars_dir_files(host, dir, depth, 1, extensions, files_matching,
           ignore_patterns, task.include_vars_ignore_unknown_extensions || false, combined, included)
        message, loaded_paths = failure
        finish_include_vars_failure(task, host, message, loaded_paths)
        return
      end
      behaviour = task.include_vars_hash_behaviour.try { |raw| substitutor.substitute(raw, strict: true).strip }
      combined = include_vars_apply_hash_behaviour(behaviour, vars_context, name_key, combined)

      # The changed_when:/failed_when: verdict over the whole directory
      # load, with the queued layer reflected like real does before the
      # clauses run; a raising/True clause fails the task and drops the
      # layer (PendingChanges - see #commit_include_vars_pending).
      result = apply_changed_failed_when(task, include_vars_success_result(name_key, combined, included), vars_context, host)
      failed = Krikri.result_failed_flag(result)
      unless failed
        layer = include_vars_pending_layer(task, name_key, combined)
        # The walk already recorded each file's own origins at its load
        # (per-file keys, the right attribution - and the lookup is guarded
        # to keys the store holds, so a dropped layer leaves them inert).
        commit_include_vars_pending(host, task, layer, [] of {String, Hash(String, JSON::Any)}, name_key)
        # include_vars books its result itself (never through
        # merge_ansible_facts), so its empty cacheable-fact layer - real's
        # action plugin always registers one - is applied here, at the
        # success verdict (issue #2840). The loaded files' reserved-name
        # warnings print at the same verdict (see #warn_reserved_include_vars).
        warn_reserved_include_vars(task, included, name_key)
        write_empty_cacheable_fact_layer(host, task)
      end

      if register_name = task.register
        register_result(host, register_name, result) unless register_name.empty?
      end

      # A delegated include_vars: dir: load prints the `-> delegate`
      # label on its ok line, same as the file: form (CallbackBase.
      # host_label reads the task keyword even though the action itself
      # ran controller-side).
      delegate_target = delegate_display_target(task, host, vars_context)
      display_include_vars_verdict(task, host, result, vars_context,
        delegate_target: delegate_target, ignore_errors: task.ignore_errors?)
      if failed
        include_vars_failure_stats(task, host, result)
      else
        @results[host.name]["ok"] += 1
        @results[host.name]["changed"] += 1 if Krikri.result_changed_flag(result)
      end
    end

    # Depth-limited, sorted directory walk for dir:-mode include_vars: -
    # mirrors Ansible's _traverse_dir_depth (walk results sorted by
    # root path, files within each dir sorted; depth 0 = unlimited, the
    # top dir itself is depth 1). `level` starts at 1 for the top dir.
    #
    # The walk and the load are FUSED because real interleaves them
    # (_traverse_dir_depth yielding into _load_files_in_dir): a rejection
    # (unknown extension, a file that is not a dict) fails the task with
    # the paths already appended in ansible_included_var_files, while the
    # values those paths loaded are dropped - real's run() breaks out of
    # its root loop before results.update, so ansible_facts stays empty.
    # Returns {real's message, included-so-far} on the first rejection,
    # nil when every candidate was accepted.
    private def load_include_vars_dir_files(host : Host, current : String, depth : Int32, level : Int32,
                                            extensions : Array(String), files_matching : Regex?,
                                            ignore_patterns : Array(Regex), ignore_unknown_extensions : Bool,
                                            combined : Hash(String, JSON::Any), included : Array(String)) : {String, Array(String)}?
      subdirs = [] of String
      Dir.children(current).sort.each do |entry|
        path = File.join(current, entry)
        if File.directory?(path)
          subdirs << path
          next
        end
        next if files_matching && !files_matching.matches?(entry)
        next if ignore_patterns.any?(&.matches?(entry))
        ext = File.extname(entry).lstrip('.')
        unless extensions.includes?(ext)
          # Ansible's default: an unknown-extension candidate file
          # fails the whole task - only ignore_unknown_extensions: true
          # skips it silently. The message carries Python's repr of the
          # full path, single quotes included.
          next if ignore_unknown_extensions
          return {"#{ResultDisplay.python_repr_string(path)} does not have a valid extension: #{extensions.join(", ")}", included.dup}
        end
        loaded = begin
          RoleLoader.load_include_vars_file(path)
        rescue ex : RoleLoader::VarsFileNotDictError
          return {ex.message || "#{ResultDisplay.python_repr_string(path)} must be stored as a dictionary/hash", included.dup}
        rescue ex
          return {include_vars_parse_failure_message(path, ex), included.dup}
        end
        # The reserved-name warning waits for the walk's success verdict
        # (see #warn_reserved_include_vars).
        loaded.each { |key, value| combined[key] = value }
        record_include_var_origins(host, path, loaded)
        included << path
      end
      return nil if depth != 0 && level >= depth
      subdirs.each do |sub|
        if err = load_include_vars_dir_files(host, sub, depth, level + 1, extensions, files_matching,
             ignore_patterns, ignore_unknown_extensions, combined, included)
          return err
        end
      end
      nil
    end

    # The path real's _set_root_dir builds for a dir: argument, which is
    # what its two directory failures name: without a role it joins the
    # including file's own directory onto the argument, so the message is
    # always absolute; inside a role, a `vars/`-prefixed argument is used
    # as written only when that path exists, and everything else lands
    # under the role's vars/ directory.
    private def include_vars_dir_error_path(task : Task, candidate : String) : String
      return candidate if candidate.starts_with?("/")
      if role_dir = task.role_path
        if candidate.split('/').first? == "vars"
          joined = File.join(role_dir, candidate)
          return File.exists?(joined) ? joined : candidate
        end
        return File.join(role_dir, "vars", candidate)
      end
      # A plain task's Origin is its own file's position, and krikri-playbook
      # runs with the invocation directory as cwd otherwise.
      if source = task.source_file
        return File.expand_path(candidate, File.dirname(source))
      end
      File.expand_path(candidate)
    end

    # real's include_vars action, after a successful load:
    #
    #     if self.hash_behaviour is not None and self.hash_behaviour != C.DEFAULT_HASH_BEHAVIOUR:
    #         existing = {k: v for k, v in task_vars.items() if k in results}
    #         results = combine_vars(existing, results, merge=self.hash_behaviour == 'merge')
    #
    # so `hash_behaviour: merge` keeps the nested mappings a variable
    # already held where the loaded file does not override them, while
    # `replace` leaves the freshly loaded dict alone. real's own comparison
    # against C.DEFAULT_HASH_BEHAVIOUR only suppresses this branch when the
    # project configured merge globally, and that configuration merges every
    # variable layer instead (which krikri does not model) - so merging on
    # the argument alone reproduces real's OBSERVED result under both
    # settings.
    # `results` is the loaded dict, or that dict wrapped under `name:`, so
    # with a name the merge happens between the whole named variable and
    # the file, and without one it happens per colliding key. krikri's
    # task vars context stands in for real's task_vars.
    private def include_vars_apply_hash_behaviour(behaviour : String?, vars_context : Hash(String, JSON::Any),
                                                  name_key : String?, loaded : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      return loaded unless behaviour == "merge"
      if name_key
        existing = vars_context[name_key]?
        return loaded unless existing
        return include_vars_deep_merge(existing, JSON::Any.new(loaded)).as_h
      end
      loaded.each_key do |key|
        existing = vars_context[key]?
        next unless existing
        loaded[key] = include_vars_deep_merge(existing, loaded[key])
      end
      loaded
    end

    # ansible's combine_vars(a, b, merge=True): b wins at every leaf, but a
    # key both sides hold as a mapping recurses, so a's nested keys survive
    # wherever b has none.
    private def include_vars_deep_merge(existing : JSON::Any, loaded : JSON::Any) : JSON::Any
      loaded_hash = loaded.as_h?
      existing_hash = existing.as_h?
      return loaded unless loaded_hash && existing_hash
      merged = existing_hash.dup
      loaded_hash.each do |key, value|
        merged[key] = if (previous = existing_hash[key]?) && previous.as_h? && value.as_h?
                        include_vars_deep_merge(previous, value)
                      else
                        value
                      end
      end
      JSON::Any.new(merged)
    end

    # resolve_include_vars_path's directory counterpart - same search
    # roots (role vars/, the role root above it, the including file's
    # directory, the role root, the role's tasks/, the process cwd) but
    # accepts a path that EXISTS at the candidate (the caller then
    # distinguishes "missing" from "exists but not a directory",
    # Ansible's own two distinct error messages).
    private def resolve_include_vars_dir_path(task : Task, candidate : String) : String?
      return File.exists?(candidate) ? candidate : nil if candidate.starts_with?("/")

      roots = [] of String
      if vars_dir = task.role_vars_dir
        roots << vars_dir
        roots << File.dirname(vars_dir)
      end
      task.include_file_dir.try { |dir| roots << dir }
      task.role_path.try { |role_dir| roots << role_dir }
      task.role_path.try { |role_dir| roots << File.join(role_dir, "tasks") }
      roots << Dir.current

      roots.each do |root|
        path = File.expand_path(candidate, root)
        return path if File.exists?(path)
      end
      nil
    end

    # Real include_vars.py's `scope[self.return_results_as_name] =
    # results` runs whenever the `name:` value is Python-TRUTHY,
    # regardless of whether the file load succeeded - so a missing file
    # with `name: 27` still reports `ansible_facts: {"27": {}}`. The
    # value's own type decides: a truthy scalar (string, int, float, bool
    # true) wraps the results under its key - the JSON dump stringifies
    # the key the way Python's JSON encoder does non-string dict keys
    # (int 27 -> "27", true -> "true", 27.5 -> "27.5"); a falsy value
    # (0/0.0/false/""/null/[]/{}) skips the wrap entirely; a truthy
    # unhashable container (list/dict) raises TypeError at the dict-key
    # assignment - "unhashable type: '_AnsibleTaggedList' /
    # '_AnsibleTaggedDict'" - which aborts the action AFTER the file
    # lookup but BEFORE any result dict exists, superseding every
    # file/dir error while still losing to arg validation and to the
    # args-templating failures. Returns {wrapped key or nil, unhashable
    # type name or nil}; the `name:` value itself rides the parser's
    # NON_STRING_PARAM_PREFIX marker for non-string literals (see
    # parse_include_vars_task).
    private def include_vars_name_shape(task : Task) : {String?, String?}
      name = task.include_vars_name
      return {nil, nil} unless name
      if native = Krikri.non_string_scalar(name)
        case raw = native.raw
        when Bool    then raw ? {"true", nil} : {nil, nil}
        when Int64   then raw != 0 ? {raw.to_s, nil} : {nil, nil}
        when Float64 then raw != 0.0 ? {raw.to_s, nil} : {nil, nil}
        when Nil     then {nil, nil}
        when Array   then raw.empty? ? {nil, nil} : {nil, "_AnsibleTaggedList"}
        when Hash    then raw.empty? ? {nil, nil} : {nil, "_AnsibleTaggedDict"}
        else              {nil, nil}
        end
      else
        name.empty? ? {nil, nil} : {name, nil}
      end
    end

    # The ansible_facts dict an include_vars result carries: the loaded
    # vars wrapped under the truthy `name:` key, or bare.
    private def include_vars_wrapped_facts(name_key : String?, loaded : Hash(String, JSON::Any)) : JSON::Any
      return JSON::Any.new(loaded) unless name_key
      JSON::Any.new({name_key => JSON::Any.new(loaded)} of String => JSON::Any)
    end

    # The ansible_facts dict a FAILED include_vars result carries: the
    # (empty) loaded dict, wrapped under the truthy `name:` key.
    private def include_vars_failure_facts(name_key : String?) : JSON::Any
      include_vars_wrapped_facts(name_key, Hash(String, JSON::Any).new)
    end

    # The variable-STORE key for the `name:` wrap - only a plain STRING
    # name defines a variable krikri's string-keyed store can hold. A
    # truthy non-string name (int/float/bool literal) stores the facts
    # under the NATIVE key in real (Python dict key 27/True), which is
    # unreachable through every string-keyed lookup (`lookup('vars',
    # '27')` is undefined in Ansible 2.19.11, live-verified) - so krikri
    # records nothing rather than defining a string-keyed variable real
    # does not have; the register and result ansible_facts still carry
    # the wrapped key. A nil name_key (falsy or absent name) means real
    # merges the file's own keys.
    private def include_vars_store_key(task : Task, name_key : String?) : String?
      return nil unless name_key
      name = task.include_vars_name
      return nil if name.nil? || name.empty? || !Krikri.non_string_scalar(name).nil?
      name
    end

    # The variable layer one include_vars load queues - real's
    # `register_host_variables(results, VariableLayer.INCLUDE_VARS)`: the
    # loaded dict, or that dict wrapped under the truthy `name:` key (and
    # nothing at all for a truthy non-string name, whose native dict key no
    # string-keyed store holds - see #include_vars_store_key). This is what
    # TaskContext.update_task_vars reflects into task vars mid-run (so a
    # later loop item of the same task sees an earlier item's load even if
    # that item failed) and what the strategy's success-only walk later
    # sets on the host.
    private def include_vars_pending_layer(task : Task, name_key : String?, loaded : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      layer = Hash(String, JSON::Any).new
      if store_key = include_vars_store_key(task, name_key)
        layer[store_key] = JSON::Any.new(loaded)
      elsif name_key.nil?
        loaded.each { |key, value| layer[key] = value }
      end
      layer
    end

    # One successful include_vars load's result, in the shape the action
    # returns (super().run()'s `changed: false` plus its own keys - no
    # `msg:` on success): changed_when:/failed_when: then run over it like
    # over any task result (see #apply_changed_failed_when), and the
    # field-led export turns it into real's registered order (changed,
    # failed, ansible_facts, [exception], msg, [changed_when_result],
    # [failed_when_result], ansible_included_var_files).
    private def include_vars_success_result(name_key : String?, loaded : Hash(String, JSON::Any), included_files : Array(String)) : JSON::Any
      h = Hash(String, JSON::Any).new
      h["changed"] = JSON::Any.new(false)
      h["ansible_facts"] = include_vars_wrapped_facts(name_key, loaded)
      h["ansible_included_var_files"] = JSON::Any.new(included_files.map { |path| JSON::Any.new(path) })
      JSON::Any.new(h)
    end

    # Applies one load's queued layer (and its values' origins) to the
    # host's variable store - the vars-apply point, real's strategy walking
    # PendingChanges in its NON-FAILED branch only. A task (or loop
    # aggregate) that ends failed never reaches this, so the whole layer -
    # every earlier loop item's load included - is dropped (live-verified
    # vs 2.21.6: `failed_when: true` over a successful load leaves the
    # loaded keys undefined, and a loop whose later item fails drops the
    # earlier items' vars; issue #3003). *pending_origins* carries each
    # load's {path, loaded} pair for #record_include_var_origins.
    private def commit_include_vars_pending(host : Host, task : Task, layer : Hash(String, JSON::Any),
                                            pending_origins : Array({String, Hash(String, JSON::Any)}), name_key : String?) : Nil
      store = (@included_vars[host.name] ||= Hash(String, JSON::Any).new)
      if name_key && (store_key = include_vars_store_key(task, name_key))
        UnsafeValues.alias_binding(store_key, layer[store_key]) if layer.has_key?(store_key)
      end
      layer.each { |key, value| store[key] = value }
      @hv_generation += 1
      pending_origins.each { |(path, loaded)| record_include_var_origins(host, path, loaded) }
    end

    # One loop item's registered results[] entry, in real's per-item shape:
    # the item's own result with the controller's `exception:
    # \"(traceback unavailable)\"` on failed entries and the loop bindings
    # (ansible_loop_var + the item) merged in - the same bookkeeping
    # finish_looped_task does for a generic looped task's entries, before
    # the aggregate's ResultShape normalization restacks them (fields lead,
    # loop wrapper next, the action's own keys last).
    private def include_vars_item_entry(result : JSON::Any, task : Task, item : JSON::Any, loop_index : Int32) : JSON::Any
      entry = result.as_h?.try(&.dup) || Hash(String, JSON::Any).new
      backfill_failure_exception(entry, suppress: entry.has_key?("_ansible_no_exception_backfill"))
      strip_private_result_keys(entry)
      append_loop_item_bindings(task, entry, item, loop_index)
      JSON::Any.new(entry)
    end

    # The console half of an include_vars verdict (ok:/changed:/fatal
    # lines, [ERROR] chain, `...ignoring`). Deliberately NOT
    # finish_single_task: include_vars books its result itself - never
    # through merge_ansible_facts, whose fact merge would wrongly publish
    # the loaded keys as gathered facts - and a looped task's register:/
    # stats belong to its aggregate, not its items. The stashed chain a
    # raising changed_when:/failed_when: clause left (deferred for looped
    # shapes) prints just before this result's own line, where Ansible
    # puts it.
    private def display_include_vars_verdict(task : Task, host : Host, result : JSON::Any, vars_context : Hash(String, JSON::Any),
                                             item_label : String? = nil, loop_item : JSON::Any? = nil,
                                             delegate_target : String? = nil, ignore_errors : Bool = false,
                                             loop_index : Int32? = nil) : Nil
      TaskExecutor.flush_deferred_finalization_error_block(result)
      ResultDisplay.display_result(host, result, @diff_mode,
        item_label: item_label, ignore_errors: ignore_errors,
        no_log: include_vars_no_log?(task, host), module_name: task.module_name,
        delegate_target: delegate_target, source_task: task,
        loop_item: loop_item, loop_var_name: task.loop_var,
        loop_index_var: task.index_var, loop_index: loop_index)
    end

    # The register a zero-item include_vars: loop leaves behind: real's
    # TaskExecutor._run_loop returns this exact aggregate for an empty loop
    # (live-verified vs 2.21.6 - an empty include_vars:, include_tasks: and
    # debug: loop all register it), both reason keys included, with
    # `failed: false` and an empty `results` list so the common
    # `result.results | items2dict(...)` idiom yields an empty dict.
    private def register_include_vars_empty_loop(task : Task, host : Host) : Nil
      register_name = task.register
      return if register_name.nil? || register_name.empty?

      # Real tags this value with deprecate_value, so a later read of the
      # whole aggregate warns - see ResultDisplay.emit_skipped_reason_deprecation.
      Krikri::ResultDisplay.mark_deprecated_skipped_reason("No items in the list")
      register_result(host, register_name, JSON::Any.new({
        "changed"        => JSON::Any.new(false),
        "failed"         => JSON::Any.new(false),
        "skipped"        => JSON::Any.new(true),
        "skip_reason"    => JSON::Any.new("No items in the list"),
        "skipped_reason" => JSON::Any.new("No items in the list"),
        "results"        => JSON::Any.new([] of JSON::Any),
      } of String => JSON::Any))
    end

    # Ansible evaluates the task's changed_when:/failed_when: clauses over
    # the include_vars action's RETURNED failure result exactly as over any
    # module result, so its verdicts ride the result and `failed_when:
    # false` un-fails it into a plain ok result (live-verified vs 2.21.6:
    # a missing file with `changed_when: False` carries
    # changed_when_result: false on both the fatal dump and the register).
    # A controller-side args-finalization failure is raised BEFORE that
    # evaluation block, so its result never carries verdicts and neither
    # clause can rescue it (live-verified: an undefined path still fails
    # under failed_when: false).
    private def finish_include_vars_failure(task : Task, host : Host, message : String,
                                            included_files : Array(String) = [] of String) : Nil
      action_failure = message == "include_vars: null file" || include_vars_action_failure?(message)
      result = build_include_vars_failure_result(task, host, message, included_files)
      if action_failure
        result = apply_include_vars_changed_failed_when(task, host, result)
        unless Krikri.result_failed_flag(result)
          include_vars_suppressed_result_success(task, host, result)
          return
        end
      end

      if register_name = task.register
        register_result(host, register_name, result) unless register_name.empty?
      end
      ResultDisplay.display_result(host, result, @diff_mode, ignore_errors: task.ignore_errors?, no_log: include_vars_no_log?(task, host), module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      include_vars_failure_stats(task, host, result)
    end

    # The include_vars action's own argument-validation failures ("X is
    # not a valid option in include_vars", "You are mixing file only and
    # dir only arguments, these are incompatible") - Ansible's
    # AnsibleActionFail shape: the fatal dump carries ONLY changed + the
    # wrapped "Task failed: ..." msg (no ansible_facts/message keys), the
    # [ERROR] block is the single-level chain over the unwrapped text,
    # and failed_when:/ignore_errors: apply as to any task failure.
    private def finish_include_vars_arg_failure(task : Task, host : Host, message : String) : Nil
      result_json = Krikri.mark_raised_action_exception(JSON::Any.new({
        "changed"               => JSON::Any.new(false),
        "failed"                => JSON::Any.new(true),
        "msg"                   => JSON::Any.new("Task failed: #{message}"),
        "_ansible_action_level" => JSON::Any.new(true),
        "_ansible_error_detail" => JSON::Any.new(message),
      } of String => JSON::Any))
      suppressed = begin
        vars_context = build_vars_context(task, host)
        result = apply_changed_failed_when(task, result_json, vars_context, host)
        !result["failed"].as_bool
      rescue
        false
      end

      if suppressed
        include_vars_suppressed_success(task, host)
        return
      end

      # real registers the failed result like any other task failure
      # (live-verified vs 2.21.6: include_vars: with an invalid action
      # argument + register:+ignore_errors: leaves the register DEFINED as
      # {changed, failed, exception, msg} - the AnsibleActionFail shape -
      # so a later `when: reg is succeeded` evaluates against a failed
      # result and skips, where an undefined register instead poisoned the
      # when: itself, issue #1124). register_result dups the hash before
      # reordering/stripping, so the display below still sees the private
      # _ansible_* markers.
      if register_name = task.register
        register_result(host, register_name, result_json) unless register_name.empty?
      end
      ResultDisplay.display_result(host, result_json, @diff_mode, ignore_errors: task.ignore_errors?, no_log: include_vars_no_log?(task, host), module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      include_vars_failure_stats(task, host, result_json)
    end

    # Which failures are the include_vars ACTION's own (real raises an
    # AnsibleError inside run(), so the result carries `message:` under a
    # bare "Task failed: Action failed: Unknown error." block) rather than
    # an args-templating failure, which gets the "Finalization of task
    # args ... failed: Error while resolving value for '<key>'" chain.
    # The dir: walk's rejections are action failures: its extension check,
    # its not-a-directory check and _load_files' "must be stored as a
    # dictionary/hash" all run in the action plugin, after templating.
    private def include_vars_action_failure?(message : String) : Bool
      message.starts_with?("include_vars: file not found: ") ||
        message.starts_with?("include_vars: falsy file not found: ") ||
        message.starts_with?("include_vars: could not parse ") ||
        message.starts_with?("include_vars: not a dictionary: ") ||
        message.ends_with?(" directory does not exist") ||
        message.ends_with?(" is not a directory") ||
        message.ends_with?(" must be stored as a dictionary/hash") ||
        message.includes?(" does not have a valid extension: ")
    end

    # The `message:` real's action builds for a file it could not parse:
    # AnsibleYAMLParserError's str(), i.e. the YAML error layer's own
    # heuristic message (see YamlSyntaxError#ansible_message) - never the
    # path or libyaml's positions, and never libyaml's context-last
    # ordering.
    private def include_vars_parse_failure_message(path : String, ex : Exception) : String
      detail = case ex
               when YamlSyntaxError then ex.ansible_message
               else                      ex.message || "invalid YAML"
               end
      "include_vars: could not parse #{path}: #{detail}"
    end

    # The `message:` value Ansible's own failed include_vars: result
    # carries, or nil when the failure is not a load failure (the
    # undefined-var finalization shape carries no `message` key).
    private def include_vars_failure_detail(task : Task, message : String) : String?
      if message.starts_with?("include_vars: file not found: ")
        include_vars_file_not_found_message(task, message.sub("include_vars: file not found: ", ""))
      elsif message.starts_with?("include_vars: falsy file not found: ")
        include_vars_file_not_found_message(task, message.sub("include_vars: falsy file not found: ", ""), falsy_native: true)
      elsif message.starts_with?("include_vars: not a dictionary: ")
        message.sub("include_vars: not a dictionary: ", "")
      elsif message.ends_with?(" directory does not exist") ||
            message.ends_with?(" is not a directory") ||
            message.ends_with?(" must be stored as a dictionary/hash") ||
            message.includes?(" does not have a valid extension: ")
        # Already AnsibleError's own str(): reported verbatim.
        message
      elsif message.starts_with?("include_vars: could not parse ")
        # YamlSyntaxError#ansible_message is already AnsibleYAMLParserError's
        # own str() text (its heuristics ran on the offending line); the
        # libyaml reordering below only serves error texts that reach here
        # without one.
        raw = message.sub(/\Ainclude_vars: could not parse [^:]*: /, "")
        if m = raw.match(/\A(.*?) at line \d+, column \d+, (while [^,]*?) at line \d+, column \d+\z/)
          "YAML parsing failed: #{m[2].capitalize} #{m[1]}."
        else
          "YAML parsing failed: #{raw}"
        end
      end
    end

    # A suppressed (failed_when:-false) include_vars: failure still
    # SUCCEEDS, so its (empty) queued layer applies like any ok result's:
    # real defines the truthy `name:` as an empty hash and sets nothing at
    # all without one, and the name:'s own reserved-name warning fires at
    # that same apply point (live-verified vs 2.21.6 - see
    # #include_vars_pending_layer and finish_include_vars_failure's
    # history note).
    private def include_vars_suppressed_success(task : Task, host : Host, detail : String? = nil,
                                                included_files : Array(String) = [] of String) : Nil
      name_key, _ = include_vars_name_shape(task)
      empty = Hash(String, JSON::Any).new
      commit_include_vars_pending(host, task, include_vars_pending_layer(task, name_key, empty),
        [] of {String, Hash(String, JSON::Any)}, name_key)
      warn_reserved_include_vars(task, [] of String, name_key)
      if register_name = task.register
        unless register_name.empty?
          # 2.21's field-led registered shape for a failed result its
          # failed_when: un-failed (live-verified vs 2.21.6): changed/
          # failed/ansible_facts lead, the verdict pair follows - the
          # action's own captured exception MOVES to
          # failed_when_suppressed_exception, and the controller-side
          # raise that would have generated `msg` never happens (failed is
          # False), so the shape carries no msg at all - and the action's
          # message/ansible_included_var_files close the tail.
          registered = Hash(String, JSON::Any).new
          registered["changed"] = JSON::Any.new(false)
          registered["failed"] = JSON::Any.new(false)
          registered["ansible_facts"] = include_vars_wrapped_facts(name_key, empty)
          registered["failed_when_result"] = JSON::Any.new(false)
          registered["failed_when_suppressed_exception"] = JSON::Any.new("(traceback unavailable)")
          registered["message"] = JSON::Any.new(detail) if detail
          registered["ansible_included_var_files"] = JSON::Any.new(included_files.map { |path| JSON::Any.new(path) })
          register_result(host, register_name, JSON::Any.new(registered))
        end
      end
      # A failed_when:-suppressed delegated include_vars: still prints
      # the `-> delegate` label on its ok line (CallbackBase.host_label
      # reads the task keyword even though the action itself ran
      # controller-side).
      delegate_target = delegate_display_target(task, host)
      ok_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
      puts "ok: [#{ok_host_label}]".colorize(:green)
      @results[host.name]["ok"] += 1
    end

    # A failed_when:-suppressed include_vars action failure, already
    # evaluated and displayed as a result dict: the empty name: layer
    # still commits like any ok include_vars, the registered shape keeps
    # every verdict field the clauses added (and drops the controller's
    # wrapped msg, which real never generates for a failure it un-fails),
    # and the task counts as ok - not ignored, unlike ignore_errors:.
    private def include_vars_suppressed_result_success(task : Task, host : Host, result : JSON::Any,
                                                       already_displayed : Bool = false) : Nil
      name_key, _ = include_vars_name_shape(task)
      commit_include_vars_pending(host, task,
        include_vars_pending_layer(task, name_key, Hash(String, JSON::Any).new),
        [] of {String, Hash(String, JSON::Any)}, name_key)
      warn_reserved_include_vars(task, [] of String, name_key)
      if register_name = task.register
        register_result(host, register_name, result) unless register_name.empty?
      end
      unless already_displayed
        display_include_vars_verdict(task, host, result, Hash(String, JSON::Any).new)
      end
      @results[host.name]["ok"] += 1
      @results[host.name]["changed"] += 1 if Krikri.result_changed_flag(result)
    end

    # Runs the include_vars action failure's changed_when:/failed_when:
    # clauses. A raising build_vars_context (the vars: block itself failed
    # to resolve) leaves the raw failure untouched, as before.
    private def apply_include_vars_changed_failed_when(task : Task, host : Host, result : JSON::Any,
                                                       vars_context : Hash(String, JSON::Any)? = nil,
                                                       defer_block : Bool = false) : JSON::Any
      context = vars_context || build_vars_context(task, host)
      evaluated = apply_changed_failed_when(task, result, context, host, defer_block: defer_block)
      finalize_include_vars_clause_result(evaluated)
    rescue
      result
    end

    # include_vars's action-level failure msg is controller-generated
    # ("Task failed: Action failed: Unknown error."), so a failed_when:
    # verdict or a raising clause REPLACES it with the replacement error's
    # wording (live-verified vs 2.21.6); a suppressed failure carries no
    # msg at all.
    private def finalize_include_vars_clause_result(result : JSON::Any) : JSON::Any
      hash = result.as_h?
      return result unless hash
      unless Krikri.result_failed_flag(result)
        hash.delete("msg")
        return result
      end
      return result unless hash["_ansible_action_level"]?.try(&.as_bool?) == true
      if hash["failed_when_result"]?.try(&.as_bool?) == true
        hash["msg"] = JSON::Any.new("Task failed: Action failed: A 'failed_when' expression evaluated to 'True'.")
      elsif (detail = clause_failure_detail(hash["failed_when_result"]?))
        hash["msg"] = JSON::Any.new(conditional_clause_failure_text("failed_when", "Action", detail))
      elsif (detail = clause_failure_detail(hash["changed_when_result"]?))
        hash["msg"] = JSON::Any.new(conditional_clause_failure_text("changed_when", "Action", detail))
      end
      result
    end

    private def clause_failure_detail(value : JSON::Any?) : String?
      return nil unless value
      detail = value.as_s?
      detail && !detail.empty? ? detail : nil
    end

    # *result* is what rescue: reads as ansible_failed_result.
    private def include_vars_failure_stats(task : Task, host : Host, result : JSON::Any? = nil) : Nil
      if task.ignore_errors?
        @results[host.name]["ok"] += 1
        @results[host.name]["ignored"] += 1
      else
        @results[host.name]["failed"] += 1
        @failed_task_info[host.name] = {task, result} if result
        book_failure_halt(host)
      end
    end

    # include_vars's display paths must honor no_log: like every other
    # failure display. The vars context is rebuilt defensively because
    # finish_include_vars_arg_failure reaches its display from its own
    # rescue path - on any failure to build it, resolve_task_no_log's
    # nil default keeps the (safe-hide) static keyword value.
    private def include_vars_no_log?(task : Task, host : Host) : Bool
      vars_context = begin
        build_vars_context(task, host)
      rescue
        nil
      end
      resolve_task_no_log(task, vars_context)
    end

    # include_vars failures through the standard result display (Ansible 2.19.11,
    # live-verified): a missing/unparsable file is the action's own failure -
    # {ansible_facts: {}, ansible_included_var_files: [], changed: false,
    # message: <detail>, msg: "Task failed: Action failed: Unknown error"} with
    # a bare "Task failed: Action failed: Unknown error." block; an undefined
    # variable in the args is the usual multi-level finalization failure.
    # The ansible_facts dict carries the `name:` wrap (Ansible's scope
    # assignment happens regardless of the load outcome - see
    # include_vars_name_shape). The unhashable-`name:` crash itself never
    # reaches this display (every load-failure path pre-empts it before
    # calling), and the undefined-var finalization path must keep its own
    # shape - Ansible's args templating fails before the action ever runs.
    private def build_include_vars_failure_result(task : Task, host : Host, message : String,
                                                  included_files : Array(String) = [] of String) : JSON::Any
      if message == "include_vars: null file" || include_vars_action_failure?(message)
        return include_vars_action_failure_result(task, message, included_files)
      end
      # Ansible wraps the undefined-arg failure with the param its args
      # templating actually failed on: the dir: form reports 'dir'
      # (live-verified vs 2.19.11, issue #405 - almaops.vars's
      # `include_vars: {dir: "{{ vars_source }}"}` with vars_source
      # undefined reads "Error while resolving value for 'dir': ...",
      # with the innermost Origin at the dir: value, not the module
      # key), the file: form 'file', and only the free-form path
      # arrives as '_raw_params' (issue #230).
      key = free_form_call?(task) ? "_raw_params" : (task.include_vars_dir ? "dir" : "file")
      ex = UndefinedVariableError.new("Error while resolving value for '#{key}': #{message}")
      emit_finalization_error_block(task, ex, host)
      finalization_failure_json(ex, task)
    end

    # The action-level failure result shared by solo and looped include_vars
    # load failures: {ansible_facts: {}, ansible_included_var_files: [],
    # changed: false, message: <detail>, msg: "Task failed: Action failed:
    # Unknown error."} in FAILED_KEY_ORDER_INCLUDE_VARS order. The
    # ansible_facts dict carries the `name:` wrap (Ansible's scope
    # assignment happens regardless of the load outcome - see
    # include_vars_name_shape).
    private def include_vars_action_failure_result(task : Task, message : String,
                                                   included_files : Array(String) = [] of String) : JSON::Any
      name_key, _ = include_vars_name_shape(task)
      h = Hash(String, JSON::Any).new
      h["failed"] = JSON::Any.new(true)
      if message == "include_vars: null file"
        # Ansible's _find_needle('vars', None) - the dataloader refuses a
        # null lookup value WITHOUT the quoted-name form the missing-
        # file case gets, and without the "remote_src option" hint that
        # only rides AnsibleFileNotFound's help text (live-verified vs
        # 2.21.6): "Could not find file on the Ansible Controller."
        h["message"] = JSON::Any.new("Could not find file on the Ansible Controller.")
        h["ansible_included_var_files"] = JSON::Any.new([] of JSON::Any)
        h["ansible_facts"] = include_vars_failure_facts(name_key)
        h["changed"] = JSON::Any.new(false)
        # Ansible 2.19.11 carries a `warnings` entry LAST on THIS shape
        # only (live-verified: `include_vars: {name: a.yml}` with no
        # file/dir - the dataloader's "null lookup value" warning rides
        # the registered result but never the fatal dump).
        h["warnings"] = JSON::Any.new(["Invalid request to find a file that matches a \"null\" value"].map { |text| JSON::Any.new(text) })
      else
        detail = include_vars_failure_detail(task, message) || message
        h["message"] = JSON::Any.new(detail)
        # A dir: walk keeps the paths it had already loaded, even though
        # their values are discarded with the rest of the failed load.
        h["ansible_included_var_files"] = JSON::Any.new(included_files.map { |path| JSON::Any.new(path) })
        h["ansible_facts"] = include_vars_failure_facts(name_key)
        h["changed"] = JSON::Any.new(false)
      end
      h["msg"] = JSON::Any.new("Task failed: Action failed: Unknown error.")
      h["_ansible_action_level"] = JSON::Any.new(true)
      h["_ansible_error_detail"] = JSON::Any.new("Action failed: Unknown error.")
      Krikri.mark_failed_key_order(JSON::Any.new(h), FAILED_KEY_ORDER_INCLUDE_VARS)
    end

    # Which shape a missing/unparsable/faulty include_vars: file takes:
    # with_first_found: turns the found candidate into a ONE-ITEM LOOP, so
    # real reports the load failure on that item (`failed: [host]
    # (item=<candidate>) => {...}`, loop bindings included) and prints NO
    # task-level fatal afterwards, while a plain include_vars: keeps the
    # task-level one (live-verified vs 2.21.6 for hadenlabs.authorization's
    # os-specific-vars include, issue #2370).
    private def display_include_vars_load_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any), message : String, first_found_item : JSON::Any?, first_found_item_label : String?) : Nil
      if (fi = first_found_item) && (label = first_found_item_label)
        # The one candidate is that synthetic loop's only item, so its
        # index_var binding (when loop_control sets one) is 0.
        result = display_include_vars_item_failure(task, host, vars_context, fi, label, message, 0)
        if Krikri.result_failed_flag(result)
          # The trailing `...ignoring` is the aggregate's own (real's
          # v2_runner_on_failed prints it after every item line - the
          # per-item display carries none), exactly like the looped branch's
          # own aggregate (live-verified vs 2.21.6).
          puts "...ignoring".colorize(:red) if task.ignore_errors?
          include_vars_failure_stats(task, host, result)
        else
          include_vars_suppressed_result_success(task, host, result, already_displayed: true)
        end
      else
        finish_include_vars_failure(task, host, message)
      end
    end

    # A looped include_vars:'s per-item load failure (missing/unparsable
    # file) displays exactly like a solo one: Ansible runs the include_vars
    # action plugin once per loop item, so a failing item produces the
    # ordinary action-failure result - the [ERROR] "Task failed: Action
    # failed: Unknown error." block over the task's own source position,
    # then that item's `failed: [host] (item=X) => {dict}` line carrying the
    # same keys the non-looped failure shows (live-verified vs 2.19.11,
    # issue #264: a with_items: include_vars whose later item's file the
    # role does not ship). The loop bindings in the dump are ResultDisplay's
    # own per-item additions (ansible_loop_var + the item), not this dict's.
    # Ansible runs the item's changed_when:/failed_when: clauses too, so
    # its verdicts ride the item result (and failed_when: false un-fails the
    # item into ok). Returns the displayed result so the caller can book it
    # into the registered results[] entry (see #include_vars_item_entry).
    private def display_include_vars_item_failure(task : Task, host : Host, item_context : Hash(String, JSON::Any), item : JSON::Any, item_label : String, message : String, loop_index : Int32? = nil) : JSON::Any
      result = apply_include_vars_changed_failed_when(task, host,
        include_vars_action_failure_result(task, message), item_context, defer_block: true)
      display_include_vars_verdict(task, host, result, item_context, item_label: item_label,
        loop_item: item, delegate_target: delegate_display_target(task, host, item_context),
        loop_index: loop_index)
      result
    end

    # A looped include_vars:'s argument-validation failure is the
    # AnsibleActionFail shape (only changed + the wrapped msg, no
    # ansible_facts/message keys), reported per item - real raises it
    # inside the action for every item the conditional lets through
    # (live-verified vs 2.21.6: `flie:` with a two-item loop prints two
    # `failed: [host] (item=N) => {changed, failed, msg}` lines, one
    # [ERROR] chain over the task). Returns the displayed result for the
    # registered results[] entry (see #include_vars_item_entry).
    private def display_include_vars_item_arg_failure(task : Task, host : Host, item_context : Hash(String, JSON::Any), item : JSON::Any, item_label : String, message : String, loop_index : Int32? = nil) : JSON::Any
      result_json = JSON::Any.new({
        "changed"               => JSON::Any.new(false),
        "failed"                => JSON::Any.new(true),
        "msg"                   => JSON::Any.new("Task failed: #{message}"),
        "_ansible_action_level" => JSON::Any.new(true),
        "_ansible_error_detail" => JSON::Any.new(message),
      } of String => JSON::Any)
      ResultDisplay.display_result(host, result_json, @diff_mode, item_label: item_label, ignore_errors: task.ignore_errors?, no_log: include_vars_no_log?(task, host), module_name: task.module_name, delegate_target: delegate_display_target(task, host, item_context), source_task: task, loop_item: item, loop_var_name: task.loop_var, loop_index_var: task.index_var, loop_index: loop_index)
      result_json
    end

    # The "Could not find or access '<file>'" message Ansible 2.19.11
    # builds for a relative include_vars: file that matched nowhere.
    # An ABSOLUTE path gets no "Searched in:" list (the dataloader
    # never searches for it); a relative one lists every candidate the
    # search walked, in order, as "<base>/vars/<file>" then
    # "<base>/<file>" per base - the task's basedir (its role's own
    # root, or the play dir), every DECLARING role's dirs (nearest
    # first - Task.get_search_path()'s dep chain ends in the declaring
    # role; live-verified vs 2.19: a dependency whose tasks include_vars:
    # a missing file reports the dependency's own pairs, then the outer
    # role's, then its tasks/ pairs - issue #297), the directory of the
    # file the task was included from or the role's own tasks/ dir
    # (whichever applies), and finally the loader basedir. A play-level
    # task in a play dir therefore repeats the play-dir pair twice,
    # exactly as Ansible does (live-verified vs 2.19.11).
    # Ansible's AnsibleFileNotFound builds its head text from the file
    # name VALUE ITSELF, not from a generic template: only a TRUTHY
    # name renders "Could not find or access '<X>'" - a falsy one (a
    # native [] / {} / false / 0, e.g. bodsch.mpd's `include_vars:
    # "{{ lookup('first_found', params) }}"` with skip: true and no
    # candidate on Rocky 9, issue #850) falls back to the bare "Could
    # not find file", while the "Searched in:" list is built from the
    # value's str() ("[]", "False", ...) so it reads identically either
    # way. This engine's string substitution flattens a whole-expression
    # value to that str() form first, which used to make the falsy head
    # unreachable ("Could not find or access '[]'"). A falsy native
    # STRING ("") is deliberately not probed here: real's falsy-string
    # search also hits different candidate paths (the "vars/"-suffixed
    # joins), a resolution-shape gap of its own, so changing only the
    # head would half-fix it.
    # The message ends at " on the Ansible Controller.": 2.21 moved the
    # "If you are using a module ... remote_src option" sentence into
    # AnsibleFileNotFound's _default_help_text, which rides the [ERROR]
    # block's own help segment, never the failure's `message:` (see
    # NeedleLookup's header; live-verified vs 2.21.6 for honzamach
    # .accounts' missing vault/secrets.yml, issue #969).
    private def include_vars_file_not_found_message(task : Task, file : String, falsy_native : Bool = false) : String
      # An ABSOLUTE path gets no candidate list (the dataloader never
      # searches for one), which is NeedleLookup's empty-candidates shape.
      return NeedleLookup.not_found_message(file, [] of String, falsy_native) if file.starts_with?("/")
      bases = [] of String
      bases << (task.role_path || Dir.current)
      task.role_parent_paths.try(&.reverse.each { |path| bases << path })
      (task.include_file_dir || (task.role_path.try { |role| File.join(role, "tasks") })).try { |dir| bases << dir }
      bases << Dir.current
      searched = bases.flat_map do |base|
        [File.join(base, "vars", file), File.join(base, file)]
      end
      NeedleLookup.not_found_message(file, searched, falsy_native)
    end

    # Whether the include_vars file argument resolves to a FALSY
    # non-string native value - the case AnsibleFileNotFound renders
    # with the bare "Could not find file" head (see
    # include_vars_file_not_found_message). Only a whole-span `{{ }}`
    # value is probed natively (anything else is a string concat whose
    # result is a string in real too, so its truthiness matches the
    # substituted candidate's); a probe failure falls back to the
    # ordinary quoted-name head rather than inventing a failure the
    # strict substitute did not raise.
    private def include_vars_falsy_native?(substitutor : VarSubstitutor, raw : String) : Bool
      return false unless (raw.split("{{").size - 1) == 1 && (raw.split("}}").size - 1) == 1
      stripped = raw.strip
      return false unless stripped.starts_with?("{{") && stripped.ends_with?("}}")
      value = begin
        substitutor.evaluate_structured_strict(VarSubstitutor.whole_span_expression(stripped))
      rescue
        return false
      end
      return false unless value
      case native = value.raw
      when Bool                    then native == false
      when Int64                   then native == 0
      when Float64                 then native == 0.0
      when Array(JSON::Any)        then native.empty?
      when Hash(String, JSON::Any) then native.empty?
      else                              false
      end
    end

    # The failure Ansible's include_vars action produces when a FREE-FORM
    # value (its _raw_params) templates to a non-string, or nil when it is
    # text/native-undetectable. _set_args rstrips a truthy value and leaves
    # a falsy one alone - the truthy case dies on
    # `'_AnsibleTaggedList' object has no attribute 'rstrip'`, the falsy one
    # reaches _find_needle and dies in os.path.join (live-verified vs
    # 2.21.6 for list/dict/int/bool/float, both branches).
    private def include_vars_free_form_type_crash(substitutor : VarSubstitutor, task : Task) : String?
      return nil unless task.include_vars_origin_key == "include_vars"
      raw = task.include_vars_file || ""
      return nil unless (raw.split("{{").size - 1) == 1 && (raw.split("}}").size - 1) == 1
      stripped = raw.strip
      return nil unless stripped.starts_with?("{{") && stripped.ends_with?("}}")
      # This evaluation STANDS IN for the render real would make of
      # _raw_params, and rendering is what fires a top-level fact read's
      # deprecation - so the probe has to be that site too. The crash path
      # never reaches render_include_vars_path, so without it a
      # `include_vars: "{{ ansible_env }}"` lost the deprecation block real
      # prints right before `'_AnsibleTaggedDict' object has no attribute
      # 'rstrip'` (live-verified vs 2.21.6, Origin'd at the value itself).
      value = begin
        VarSubstitutor.set_current_task_param(task.source_file, task.source_line, "include_vars", raw)
        substitutor.evaluate_structured_strict(VarSubstitutor.whole_span_expression(stripped))
      rescue
        return nil
      ensure
        VarSubstitutor.pop_current_task_param
      end
      return nil unless value
      type_name = case value.raw
                  when Array(JSON::Any)        then "_AnsibleTaggedList"
                  when Hash(String, JSON::Any) then "_AnsibleTaggedDict"
                  when Bool                    then "bool"
                  when Int64                   then "_AnsibleTaggedInt"
                  when Float64                 then "_AnsibleTaggedFloat"
                  else                              return nil
                  end
      if KrikriJinjaFilters.py_truthy(value)
        "'#{type_name}' object has no attribute 'rstrip'"
      else
        "join() argument must be str, bytes, or os.PathLike object, not '#{type_name}'"
      end
    end

    # RoleLoader's auto-synthesized "Validating arguments against arg
    # spec" task (see there) - checks the role's effective vars (already
    # in vars_context via role_defaults/role_vars, same as any other role
    # task) against each declared option's `required:`/`type:`, matching
    # ansible-core's own role argument validation.
    private def execute_block(task : Task, host : Host) : Nil
      # Propagate role context BEFORE the when: check - the when-false
      # early-exit path prints each child's own "TASK [role : name]"
      # banner via print_skipped_tasks, which needs the child's
      # role_name to be set already (a skipped block's banners used to
      # lose their "role : " prefix because propagate ran only on the
      # executed path - 0x0i.systemd's "Broadcast uninstall signal" /
      # "Flush handlers" skipped-banner shape). always: children need
      # the same propagation here: they print skipped banners on this
      # path too, and without it their templated names lose the role's
      # invocation vars (a meta/main.yml dependency's own args, e.g.
      # andrewrothstein.zookeeper-cluster's openjdk_app: jre) - the
      # role's defaults/vars/main.yml names still resolved through the
      # play-wide layers, so only the dep-arg references collapsed to
      # "<< error 1 - 'x' is undefined >>" markers in the skipped
      # banner (round 2300431, warm runs only: cold ran the block, and
      # the executed path propagates always: right before running it).
      propagate_role_context(task, task.block_tasks || [] of Task)
      propagate_role_context(task, task.always_tasks || [] of Task)
      stamp_block_context_onto_static_imports(task, task.block_tasks || [] of Task)
      stamp_block_context_onto_static_imports(task, task.always_tasks || [] of Task)

      if task.when_condition
        vars_context = build_vars_context(task, host)
        when_result = false
        when_errored = false

        begin
          when_result = evaluate_when_items(task, vars_context, host)
        rescue WhenEvaluationError
          # Ansible does NOT fail the block as a unit here. A
          # block's when: is inherited by each child task, so the SAME
          # failing condition is re-evaluated once per task: the first
          # task of block: fails on it (halting the rest of that list),
          # and then rescue: and always: still run, their own first
          # tasks failing the same way. Verified live against
          # ansible-core 2.19.12 (round173, Rocky 9.6): 2 block: + 2
          # always: tasks => failed=2 (only "block one" and "always
          # one" ever run); adding a rescue: => failed=2 rescued=1.
          # Emulated by pushing the condition down onto the children and
          # falling through to the normal flow below, so the standard
          # halt/rescue/always/rescued accounting applies unchanged.
          inherit_block_when(task, task.block_tasks)
          inherit_block_when(task, task.rescue_tasks)
          inherit_block_when(task, task.always_tasks)
          when_errored = true
        end

        if when_result
          # Ansible inherits a block's when: onto every child, so a task
          # that changes a variable the condition reads (e.g. set_fact of
          # ansible_hostname) makes the later children skip.
          inherit_block_when(task, task.block_tasks)
          inherit_block_when(task, task.rescue_tasks)
          inherit_block_when(task, task.always_tasks)
        end

        unless when_errored || when_result
          # A block's when: is inherited by every task inside block: and
          # always: (verified against ansible-playbook: each gets
          # its own "skipping: [host]" line and recap count, not one
          # aggregate line for the block) - rescue: is left alone since
          # it only ever runs if the block itself actually failed, which
          # can't happen when it never ran at all.
          #
          # Only the CLAUSE that evaluated False is handed down: a block
          # nested inside a passing block carries its parent's clause
          # prepended to its when: list, and real evaluates that list
          # clause by clause, reporting the first False one as the skip's
          # false_condition - handing down the merged chain named a
          # condition the playbook never wrote (t2d.ansible_role_libvirt_vm's
          # nested autodetect blocks, issue #1733).
          failed_clause = @last_false_condition || task.when_condition
          print_skipped_tasks(task.block_tasks || [] of Task, host, failed_clause, task)
          print_skipped_tasks(task.always_tasks || [] of Task, host, failed_clause, task)
          return
        end
      end

      failed_before = @results[host.name]["failed"]
      include_failures_before = @strategy_include_failures[host.name]
      # Same snapshot as execute_block_multi's own: a host already booked
      # UNREACHABLE by the eager pass has not lost anything HERE unless
      # this block's own tasks raised the count.
      unreachable_before = @results[host.name]["unreachable"]
      # A block:'s own notify: (as opposed to notify: on one of its
      # nested tasks) fires once if ANY task inside the block/rescue/
      # always actually changed - Ansible's own block-level notify
      # semantics. Previously entirely unhandled: only a regular task's
      # own notify: was ever forwarded to HandlerRunner. Found via
      # robertdebock.swap's own "Manage swap files." block (wraps
      # "Make a swap file"/"Make swap file system"/"Mount swap", none
      # of which have their own notify:) - "Run swapon" never fired.
      changed_before = @results[host.name]["changed"]
      # Same max_fail_percentage: classification rule as
      # execute_block_multi's own body - see the comment there.
      if task.rescue_tasks || task.always_tasks
        with_pending_chain { run_task_list(task.block_tasks || [] of Task, host) }
      else
        run_task_list(task.block_tasks || [] of Task, host)
      end
      lost_in_body = @results[host.name]["unreachable"] > unreachable_before
      block_failed = @halted_hosts.includes?(host.name)

      # A host the transport lost is out of the play: ansible runs neither
      # rescue: nor always: for it (issue #1703), and the block's own
      # failure bookkeeping must not un-halt it (see the end of this
      # method).
      if block_failed && !lost_in_body && (rescue_tasks = task.rescue_tasks)
        @halted_hosts.delete(host.name)

        # The block-body failures move into "rescued" as soon as rescue:
        # is ENTERED - not only when the rescue then succeeds. Verified
        # live against ansible-core 2.19.12 (round173): a failing block
        # task plus a rescue: that ALSO fails recaps as
        # `failed=1 rescued=1`, not `failed=2` - the original body
        # failure is still rescued, and only the rescue's own failure
        # counts. Converting here (before running the rescue) keeps the
        # rescue's own failures counting normally afterwards.
        recovered = @results[host.name]["failed"] - failed_before -
                    (@strategy_include_failures[host.name] - include_failures_before)
        if recovered > 0
          @results[host.name]["failed"] -= recovered
          @results[host.name]["rescued"] += recovered
        end

        propagate_role_context(task, rescue_tasks)
        bind_failure_vars(host)
        # Same rule as execute_block_multi's rescue: - a rescue: failure
        # counts only when no always: remains to run.
        if task.always_tasks
          with_pending_chain { run_task_list(rescue_tasks, host) }
        else
          run_task_list(rescue_tasks, host)
        end
        block_failed = @halted_hosts.includes?(host.name)
      end

      if always_tasks = task.always_tasks
        # A rescue: may have lost the connection too, so re-read the
        # count rather than trusting the body's snapshot.
        unless @results[host.name]["unreachable"] > unreachable_before
          @halted_hosts.delete(host.name)
          propagate_role_context(task, always_tasks)
          run_task_list(always_tasks, host)
          block_failed ||= @halted_hosts.includes?(host.name)
        end
      end

      notify_hosts_if_changed(task, [host], {host.name => changed_before})

      lost = @results[host.name]["unreachable"] > unreachable_before
      @halted_hosts.delete(host.name)
      # new_failure: false - re-books the chain's own failure; see
      # execute_block_multi's end. force_halt for a lost host: the
      # block's ignore_errors: covers failed tasks, never a transport
      # loss (only ignore_unreachable: does).
      halt_if_failed(task, host, block_failed || lost, force_halt: lost, new_failure: false)
    end

    # Copy the *enclosing* task's role context (defaults/vars/dirs) into each
    # nested task. Used for block:/rescue:/always: nested lists and, via the
    # include_tasks path, for the tasks of an included file - in both cases
    # `nested_task` is a Task parsed independently of the enclosing one, so it
    # wouldn't otherwise know it belongs to a role. Without this, a
    # `template:`/`copy:` with a role-relative `src:` (e.g. os_hardening's
    # `src: etc/systemd/coredump.conf.d/coredumps.conf.j2`) fails to resolve
    # against the role's templates/, and role-default `when:` gates evaluate
    # undefined. Only fills gaps: defaults/vars already on the nested task win.
    private def propagate_role_context(enclosing : Task, nested_tasks : Array(Task)) : Nil
      nested_tasks.each do |nested_task|
        if (defaults = enclosing.role_defaults) && !defaults.empty?
          nested_task.role_defaults = defaults
        end
        if (role_vars = enclosing.role_vars) && !role_vars.empty?
          nested_task.role_vars = role_vars
        end
        # ansible-core 2.19 decorates a non-boolean `when:` failure with the
        # definition site of the offending value even when the task lives in
        # an included file inside a role (live-verified vs 2.19.11:
        # "at '<role>/defaults/main.yml:<line>:<col>'"); the origins travel
        # with the values they describe, so leaving them behind here silently
        # strips the location from nested/include_tasks tasks.
        if (default_origins = enclosing.role_default_origins) && !default_origins.empty?
          nested_task.role_default_origins = default_origins
        end
        if (var_origins = enclosing.role_var_origins) && !var_origins.empty?
          nested_task.role_var_origins = var_origins
        end
        nested_task.role_files_dir = enclosing.role_files_dir
        nested_task.role_templates_dir = enclosing.role_templates_dir
        nested_task.role_vars_dir = enclosing.role_vars_dir
        nested_task.role_path = enclosing.role_path
        nested_task.role_name = enclosing.role_name
        # An include_tasks: inside a dynamically include_role:'d role
        # belongs to the SAME invocation - meta: end_role in the included
        # file must end that same invocation, not fall back to the
        # role-path key (which a second include of the same role shares).
        nested_task.role_invocation_id = enclosing.role_invocation_id
        # Same shared-invocation reasoning for the run-time dependency
        # dedup tag (issue #320): the included file's tasks belong to the
        # SAME dependency occurrence as the include statement, so they
        # read the same tally entry (owner => run) and their own
        # results are what keeps that tally entry current - like
        # role_invocation_id, nil travels as nil for untagged roles.
        nested_task.role_dedup_key = enclosing.role_dedup_key
        nested_task.role_occurrence_id = enclosing.role_occurrence_id
        # RECURSE into nested block/rescue/always children: a when:-false
        # BLOCK is skipped in execute_task before execute_block's own
        # propagation ever runs, and its children's banners print via
        # print_skipped_tasks - without recursion they had no role_name
        # and lost their "role : " prefix (0x0i.systemd's "Broadcast
        # uninstall signal" / "Flush handlers" skipped banners; same
        # shape in kyl191.openvpn).
        propagate_role_context(nested_task, nested_task.block_tasks || [] of Task)
        propagate_role_context(nested_task, nested_task.rescue_tasks || [] of Task)
        propagate_role_context(nested_task, nested_task.always_tasks || [] of Task)
        # Same reasoning as role_loader.cr's own include_role_dir fix -
        # a nested include_role: reached via this include_tasks: must
        # still search from the playbook root, not this included file's
        # own directory (already wrongly baked into nested_task.
        # include_role_dir by the initial parse_task call).
        if include_role_dir = enclosing.include_role_dir
          nested_task.include_role_dir = include_role_dir
        end
        # ansible_parent_role_names - an include_tasks: inside a role
        # doesn't itself change the parent-role chain (only include_role:
        # pushes a new entry, in execute_include_role); a task reached
        # via include_tasks still belongs to the SAME role as its
        # enclosing task, so it inherits that role's own parent chain
        # unchanged. Without this, prometheus.prometheus's own
        # node_exporter role (whose own "Preflight" step is an
        # include_tasks:, not include_role:) lost its role_name/
        # role_parent_names for every task inside preflight.yml -
        # including the include_role: call to `_common` nested one level
        # further in, which then had no enclosing role context at all to
        # extend, so `_common`'s own direct-invocation guard assert
        # failed regardless of the real (indirect, via node_exporter)
        # invocation path.
        nested_task.role_parent_names = enclosing.role_parent_names
        nested_task.role_parent_paths = enclosing.role_parent_paths
        nested_task.ansible_collection_name = enclosing.ansible_collection_name

        # A block's own `vars:` is inherited by every task nested inside it
        # (Ansible scoping) - found via linux-system-roles/logging's
        # `Check logging inputs` block, which computes `__logging_input_names:
        # "{{ logging_inputs | map(attribute='name') | list }}"` at the block
        # level and references it from a nested looped task's `when:`.
        # Without this, build_vars_context (which only ever reads a task's
        # *own* task.vars) never saw the block's vars at all, so
        # __logging_input_names resolved undefined - `intersect(undefined)`
        # returned empty, tripping the "includes undefined logging_inputs
        # item" fail: unconditionally. Merged so the nested task's own vars:
        # (if any) still win over the same key inherited from the block.
        unless enclosing.vars.empty?
          merged = enclosing.vars.dup
          nested_task.vars.each { |key, value| merged[key] = value }
          nested_task.vars = merged
          # Same merge for the ORIGINS of those values (see
          # Task#vars_origins): a name-template error inside a value
          # inherited from the enclosing block must report the BLOCK's
          # `vars:` entry as the Origin (live-verified vs 2.19.11:
          # `block: [...] vars: {bv: "{{ undef_bv }}"}` reports
          # site.yml:<block vars line>:<value column>), not the nested
          # task's own name line. The nested task's own stamped origins
          # win for keys it defines itself, exactly like the values.
          unless enclosing.vars_origins.empty?
            merged_origins = enclosing.vars_origins.dup
            nested_task.vars_origins.each { |key, origin| merged_origins[key] = origin }
            nested_task.vars_origins = merged_origins
          end
        end
      end
    end

    # Real 2.19.11 (live-verified, issue #239) warns on stderr at a LOOPED
    # include_tasks:'s run time - right after the TASK banner, before the
    # first `included:` line - when loop_control.loop_var names a reserved
    # word the per-iteration binding would shadow:
    #
    #   [WARNING]: Found variable using reserved name 'namespace'.
    #   Origin: <abs task file>:<line>:<col>   <- the loop_var VALUE token
    #   (2 preceding source lines + caret, origin_context_block layout)
    #
    # Only include_tasks: warns - a plain module task with the same
    # loop_control: stays silent (live-verified) - and only when a loop
    # actually binds the name: a non-looped include's loop_control is
    # ignored, no variable is bound, and nothing warns. Deduped per Origin
    # position like Display.warning's dedup, under a mutex because the
    # per-host fibers of the looped include path can reach this
    # concurrently.
    @@reserved_loop_var_warnings = Set(String).new
    RESERVED_LOOP_VAR_WARN_MUTEX = Mutex.new

    private def warn_reserved_loop_var(task : Task) : Nil
      return unless task.include_tasks?
      return unless task_has_loop?(task)
      loop_var = task.loop_var
      return unless loop_var && PlaybookParser::RESERVED_VAR_NAMES.includes?(loop_var)
      path = task.source_file || @playbook_file
      return unless path && File.file?(path)
      lines = File.read_lines(path)
      name_idx =
        if located = locate_name_line(lines, task)
          located[0]
        else
          return unless task.source_line > 0 && task.source_line <= lines.size
          task.source_line - 1
        end
      return unless (pos = locate_param_key_position(lines, name_idx, "loop_var"))
      dedup_key = "#{File.expand_path(path)}:#{pos[0] + 1}:#{pos[1]}"
      RESERVED_LOOP_VAR_WARN_MUTEX.synchronize do
        return if @@reserved_loop_var_warnings.includes?(dedup_key)
        @@reserved_loop_var_warnings << dedup_key
        STDERR.puts "[WARNING]: Found variable using reserved name '#{loop_var}'."
        STDERR.puts origin_context_block(path, lines, pos[0] + 1, pos[1])
        STDERR.puts
      end
    end

    # Runs a nested task list (block:/rescue:/always:), printing its own
    # TASK header per task since these live inside a block rather than the
    # play's top-level task list, so `run` never prints one for them. Stops
    # early once the host halts (a task failed without ignore_errors).
    # *deferred*, when given, parks this host's per-iteration load results
    # (see DeferredInclude) instead of printing their `included:` lines and
    # running them - the multi-host looped caller drains them together so
    # every host's include is processed before any included task runs.
    private def execute_include_tasks(task : Task, host : Host, deferred : Array(DeferredInclude)? = nil) : Nil
      with_runtime_include_depth_guard("tasks") { execute_include_tasks_impl(task, host, deferred) }
    end

    private def execute_include_tasks_impl(task : Task, host : Host, deferred : Array(DeferredInclude)? = nil) : Nil
      begin
        # loop_lenient_vars: a looped include_tasks:'s own vars: render
        # with `item` unbound here, but Ansible only ever evaluates
        # them per actual iteration - a zero-iteration loop (stackhpc.luks
        # round 960004: `with_items: "{{ luks_devices }}"` over the role's
        # empty `luks_devices: []` default, vars: calling the role-local
        # `item | luks_key` filter) never evaluates them at all and the
        # whole include is a plain skip. The included tasks see the raw
        # include vars: re-rendered with THIS iteration's item bound
        # (threaded into each included task's own vars below), so the
        # pre-loop render failing here is never the authoritative verdict.
        # See build_vars_context's loop_lenient_vars comment.
        base_vars_context = build_vars_context(task, host, loop_lenient_vars: task_has_loop?(task))
      rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
        # Same degrade-to-one-clean-failed-task shape as the multi-host
        # execute_include_tasks_multi path's own build_vars_context
        # rescue: the include_tasks: statement's own `vars:` block used
        # an unknown filter, Ansible fails just that include task
        # with "No filter named 'X'." instead of the whole process
        # crashing out of execute_task's include_tasks dispatch.
        swallow_when_error(task, host, WhenEvaluationError.new(ex.message || "Failed to render task vars"), pre_keyword: false)
        return
      end
      # Must mirror the general task path's fallback chain (see the
      # equivalent block above execute_looped_task) - a bare `loop: "{{
      # var }}"` scalar-template loop on an include_tasks: (robertdebock.
      # users' own "Loop over users_groups"/"Loop over users") only ever
      # populated task.loop_items when the loop was written as a literal
      # YAML list. The template form fell through to the single-run
      # `else` branch below with no item bound at all, so a custom
      # loop_var like `group`/`user` resolved as "undefined" instead of
      # looping once per list entry.
      #
      # resolve_loop_items_or_raise: round174 matrix scenario 12a - a
      # genuinely undefined loop: source must fail this include_tasks:
      # task itself, BEFORE the included file is ever entered -
      # Ansible never reaches the included task at all. swallow_when_error
      # below is the same task-level (no item_label) failure shape run_
      # include_tasks_once's own WhenEvaluationError rescue uses.
      begin
        # Loop-source resolution sees the alias-free snapshot (Ansible's own scoping - see #synthesize_legacy_ssh_aliases).
        loop_vars_context = loop_source_vars_context(task, host, base_vars_context)
        loop_items = resolve_loop_items_or_raise(task, host, loop_vars_context) do
          task.loop_items || resolve_loop_dict_terms(task) ||
            resolve_first_found(task, host, loop_vars_context) ||
            resolve_fileglob(task, host, loop_vars_context) ||
            resolve_with_file(task, host, loop_vars_context) ||
            resolve_loop_template(task, loop_vars_context) ||
            resolve_loop_nested(task, loop_vars_context, host.name) ||
            resolve_loop_together(task, loop_vars_context, host.name) ||
            resolve_loop_flattened(task, loop_vars_context, host.name) ||
            resolve_loop_subelements(task, loop_vars_context) ||
            resolve_loop_filetree(task, host, loop_vars_context) ||
            resolve_loop_lookup(task, loop_vars_context)
        end
      rescue ex : LoopTypeError | LoopLookupError
        # A loop source that IS defined but resolves to a non-list (or a
        # with_<lookup>: refusal) keeps swallow_when_error's own
        # emit_loop_source_error_block + BARE-msg fatal shape - the same
        # treatment the ordinary task path's LoopTypeError | LoopLookupError
        # rescue gives (round 5410000), which swallow_when_error replicates
        # for this no-result-pipeline include path.
        swallow_when_error(task, host, ex)
        return
      rescue ex : WhenEvaluationError
        # A genuinely undefined loop-source variable (`loop: "{{ ssls }}"`,
        # `with_items: "{{ ssls }}"`) must print the same [ERROR] chain
        # block ("Task failed." + task Origin, "<<< caused by >>>" with the
        # Origin pinned at the loop VALUE token) and the prefixed
        # {"changed": false, "msg": "Task failed: ..."} fatal the ordinary
        # task path's loop-source rescue produces (executor_run_loop.cr,
        # live-verified vs 2.19.11, issue #62) - the old swallow_when_error
        # here printed a bare `fatal: [host]: FAILED! => 'ssls' is
        # undefined` instead, with no chain block and no "Task failed: "
        # prefix.
        prefixed = ex.message.to_s.starts_with?("Task failed: ") ? ex.message.to_s : "Task failed: #{ex.message}"
        emit_loop_error_chain(task, prefixed, host, ex.cause_origin, ex.failing_item_index)
        finish_single_task(task, host, loop_error_result(WhenEvaluationError.new(prefixed), task), vars_context: base_vars_context)
        return
      end

      if loop_items
        # with_first_found:'s own no-candidate-matched, skip: true case -
        # resolve_first_found returns an empty (not nil) array for it,
        # matching execute_include_vars's identical handling of the same
        # situation.
        if loop_items.empty?
          puts Krikri::Oneline.skip_line(host.name,
            Krikri::ResultDisplay.skip_line_suffix_empty_loop(
              no_log: skipped_no_log?(task, base_vars_context))).colorize(:cyan)
          @results[host.name]["skipped"] += 1
          # An empty loop source still registers the include's aggregate -
          # real's "No items in the list" shape (issue #888).
          register_include_loop_aggregate(task, host, [] of JSON::Any, true)
          return
        end

        # The item is exposed as `item` (Ansible's default) and, when
        # loop_control.loop_var is set, under that custom name too (e.g.
        # `mount` in dev-sec os_hardening's per-mountpoint include loop).
        # Real only warns about a reserved loop_var name once the loop
        # actually binds it - an undefined loop source never binds and
        # stays silent (live-verified vs 2.19.11, issue #239).
        warn_reserved_loop_var(task)
        loop_var = task.loop_var
        index_var = task.index_var
        # One entry per (flattened) item: the paths of its own values that
        # ARE a deprecated fact's own value, so a read of one trips that
        # block again (see VarSubstitutor#emit_loop_item_fact_deprecation).
        tagged_item_paths = [] of Array(Array(String))
        # Item rendering IS loop-source resolution: real templates the whole
        # loop list strictly before iterating (`run()`'s _get_loop_items),
        # so an undefined name inside an item's own `{{ }}` fails this
        # include task instead of baking this engine's literal "undefined"
        # sentinel into the item - t2d.ansible_role_libvirt_vm's
        # `with_items: "{{ libvirt_vms }}"`, whose default entry holds
        # `name: "{{ libvirt_vm_name }}"` with libvirt_vm_name never set
        # (issue #1743: krikri included volumes.yml with a 'undefined'
        # item name and ran on to a green recap where real fails here).
        # A task-level when: that is False without `item` bound still
        # skips the whole task: real only raises the loop error it
        # deferred in _get_loop_items once the conditional did not skip.
        rendered_items = begin
          with_loop_source_site(task) do
            render_loop_items_strict_or_raise(task, loop_items, loop_vars_context, host, tagged_item_paths)
          end
        rescue ex : WhenEvaluationError
          prefixed = ex.message.to_s.starts_with?("Task failed: ") ? ex.message.to_s : "Task failed: #{ex.message}"
          emit_loop_error_chain(task, prefixed, host, ex.cause_origin, ex.failing_item_index)
          finish_single_task(task, host, loop_error_result(WhenEvaluationError.new(prefixed), task), vars_context: base_vars_context)
          return
        end
        if rendered_items.nil?
          puts Krikri::Oneline.skip_line(host.name,
            Krikri::ResultDisplay.skip_line_suffix_empty_loop(
              no_log: skipped_no_log?(task, base_vars_context))).colorize(:cyan)
          @results[host.name]["skipped"] += 1
          register_skip_result(task, host)
          return
        end
        loop_items = rendered_items
        # Only now is the loop really about to iterate, which is where real's
        # _run_loop performs its loop_control check - see
        # warn_loop_var_collision.
        warn_loop_var_collision(task, base_vars_context, loop_items)
        if task.loop_items_needs_flatten?
          # with_items:'s implicit flatten(levels=1) runs on the rendered
          # values, so each element of a spliced nested list inherits its
          # source item's tagged paths.
          aligned_tagged_paths = [] of Array(Array(String))
          loop_items.each_with_index do |item, idx|
            tagged_paths = tagged_item_paths[idx]? || [] of Array(String)
            if inner = item.as_a?
              inner.size.times { aligned_tagged_paths << tagged_paths }
            else
              aligned_tagged_paths << tagged_paths
            end
          end
          loop_items = flatten_with_items_one_level(loop_items)
          tagged_item_paths = aligned_tagged_paths
        end
        looped_when_failed = false
        looped_keyword_failed = false
        block_vars_context : Hash(String, JSON::Any)? = nil
        # Ansible's loop-aggregate rule for a looped include_tasks: (same rule
        # finish_looped_task applies to a looped module task): the whole
        # looped task recaps ONCE - skipped=1 only when EVERY iteration's
        # when: was false (plus the bare trailing "skipping:" line real
        # prints for that shape, byte-verified vs ansible-core 2.19.11),
        # ok once any iteration actually ran, failed=1 when any item's
        # conditional raised (booked below from the :failed statuses).
        # The per-item "skipping: => (item=...)" lines above are display
        # only, exactly like a looped module task's per-item skip lines.
        any_iteration_ran = false
        deferred_iterations = [] of Array(Task)
        # Per-iteration entries for the registered aggregate (issue #888).
        include_loop_entries = [] of JSON::Any
        loop_items.each_with_index do |item, idx|
          vars_context = base_vars_context.dup
          # Already rendered by the strict loop-source pass above (which
          # also resolved each item's fact-read flag); binding the raw
          # value here would let a bare `when: mount.enabled | bool` see
          # unrendered "{{ ... }}" text instead of the real value.
          rendered_item = item
          item_tagged_paths = tagged_item_paths[idx]? || [] of Array(String)
          # loop_control.loop_var REPLACES "item" - ansible-core binds
          # the item ONLY under the custom name (see the task-loop sites in
          # executor_loops.cr).
          if loop_var
            vars_context[loop_var] = rendered_item
          else
            vars_context["item"] = rendered_item
          end
          vars_context["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
          if index_var
            vars_context[index_var] = JSON::Any.new(idx.to_i64)
            vars_context["ansible_index_var"] = JSON::Any.new(index_var)
          end
          # A looped include's own vars: may depend on the loop item
          # (issue #483: a `vars: first_found` keyed on `item` gated the
          # include's `when:`, and every iteration skipped because `found`
          # was still the pre-loop render "[]"), but base_vars_context was
          # built before the loop bound anything - restore the raw vars:
          # into this iteration's context and re-render with `item` bound,
          # matching the looped include_vars and ordinary looped-task
          # paths, so both the include path template and the when: see the
          # per-item values. The loop's own binding must always win over
          # an inherited one for the same key.
          task.vars.each do |key, raw_value|
            next if key == "item" || key == loop_var || key == index_var
            vars_context[key] = raw_value
          end
          item_label = include_item_display_label(task, rendered_item, vars_context, host, warn: false)
          begin
            # A looped include's per-item vars: render re-reads the loop
            # item, so a read of an item that IS a deprecated fact's own
            # value belongs to this value's declaration (see
            # with_loop_item_fact_state). The reading is captured for the
            # render that CONSUMES the value, which for an include is a
            # task inside the included file: real prints the block at the
            # include's `vars:` token when that task reads it
            # (live-verified against 2.21.6: `tasks/main.yml:16:32` for
            # riemers.ansible-gitlab-runner's looped validate include,
            # issue #2177), never at the include line itself.
            with_loop_item_fact_state(task, item_tagged_paths) do
              render_task_vars(task, vars_context, host.name)
            end
          rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
            # Net for any template-name failure that still escapes the
            # per-item vars build (render_task_vars keeps an unknown
            # filter's value raw so it fails at its own use site - issue
            # #2176): channel it through the same per-item when-failure
            # path run_include_tasks_once's own rescue uses, so the looped
            # caller's aggregate booking reports it instead of crashing
            # the process.
            swallow_when_error(task, host, WhenEvaluationError.new(ex.message), item_label: item_label, defer_stats: true, emit_chain_for_item: true, loop_item: vars_context[loop_var || "item"]?)
            looped_when_failed = true
            any_iteration_ran = true
            next
          end
          # Each include_tasks loop iteration counts as one `ok` in the
          # recap, matching Ansible (which tallies the include plus
          # every included task per iteration) - but only once the
          # include's own when: (checked inside run_include_tasks_once,
          # since it may reference this iteration's `item`) actually
          # passes. The increment used to happen unconditionally here,
          # before that check ran - a when:-gated include_tasks: that
          # ultimately skipped still got counted as `ok` AND `skipped`
          # for the same task. See the non-looped branch's comment below
          # for how this was found.
          status = run_include_tasks_once(task, host, vars_context, item_label,
            defer_when_stats: true,
            defer_run: deferred.nil?,
            collected: deferred.nil? ? deferred_iterations : nil,
            loop_entries: include_loop_entries,
            loop_index: idx,
            deferred: deferred,
            item_tagged_paths: item_tagged_paths)
          looped_when_failed = true if status == :failed
          looped_keyword_failed = true if status == :failed_keyword
          block_vars_context = vars_context
          any_iteration_ran = true unless status == :skipped
        end
        # The registered aggregate goes down BEFORE the included tasks run,
        # matching Ansible (it registers every loop iteration's include
        # before any included task executes). A loop with a raising when:
        # keeps swallow_when_error's own failed registration instead - the
        # aggregate of the non-failed entries would drop the failure.
        unless looped_when_failed || looped_keyword_failed
          register_include_loop_aggregate(task, host, include_loop_entries, false)
        end
        if looped_when_failed
          # One aggregate failure for the whole looped include task, not
          # one per raising item (see run_include_tasks_once's own rescue
          # for why). Same ignore_errors: booking swallow_when_error
          # itself makes when it books directly - including its
          # pre-post-validation rule for a raising when:.
          if task.ignore_errors_before_keyword_templating?
            @results[host.name]["ok"] += 1
            @results[host.name]["ignored"] += 1
          else
            @results[host.name]["failed"] += 1
          end
        elsif looped_keyword_failed
          # Same single booking for a keyword post-validation failure, after
          # every item's failed line has printed (issue #1499).
          book_include_loop_keyword_failure(task, host, block_vars_context || base_vars_context)
        elsif !any_iteration_ran
          # The looped task's own aggregate result hits the same export crash
          # as its items did (see #skipped_result_callback_dropped?), so its
          # trailing bare `skipping:` line never prints either (issue
          # #2378). A zero-item source never reaches here - it returns above
          # - matching real's rule that the keyword's post-validation does
          # not run for it.
          unless skipped_result_callback_dropped?(task, item_level: false, vars_context: base_vars_context)
            # The aggregate is a looped task's own result, so real dumps it
            # module-keyed too - and an include is never debug:, so the
            # "changed" key stays (issue #2894).
            puts Krikri::Oneline.skip_line(host.name,
              Krikri::ResultDisplay.skip_line_suffix_all_skipped(no_log: skipped_no_log?(task, base_vars_context))).colorize(:cyan)
          end
          @results[host.name]["skipped"] += 1
        end
        # Ansible runs a looped include in two phases: every
        # iteration's `included: ... => (item=...)` line prints under the
        # include's own banner FIRST, then the iterations' included tasks
        # run in order (pluggero.upgrade round 601548; byte-verified
        # against ansible-core 2.19.11 on testing/test-include-tasks-
        # quick.yml). The old interleave printed each iteration's tasks
        # before the next iteration's included: line - a different shape
        # than anything real produces.
        deferred_iterations.each do |included_tasks|
          run_task_list(included_tasks, host)
        end
      else
        # Non-looped include_tasks: itself counts as one `ok` in the
        # recap too, matching Ansible - the looped branch above
        # already credits this per iteration, but a plain (unlooped)
        # include_tasks: never did, undercounting the recap's `ok=`
        # tally by exactly 1 versus Ansible for every such task.
        # Found benchmarking robertdebock.openvpn's own "Setup openvpn
        # server or client" (a single, non-looped include_tasks:) -
        # functionally harmless (the included tasks all still ran
        # correctly) but a real, easily reproduced recap-count
        # divergence.
        #
        # The increment itself moved into run_include_tasks_once (after
        # its own when: check passes) rather than staying here
        # unconditionally - robertdebock.openssl's own looped `include_
        # tasks: create.yml` (loop: "{{ openssl_items }}", gated by
        # `when: openssl_items is defined`) falls into THIS branch when
        # openssl_items is undefined (the loop can't resolve, so
        # loop_items above is nil) and was being counted as both `ok`
        # and `skipped` for the same single skipped include - crediting
        # `ok` here unconditionally, then run_include_tasks_once's own
        # when:-false path adding `skipped` on top, with no when: check
        # in between.
        run_include_tasks_once(task, host, base_vars_context, nil, deferred: deferred)
      end
    end

    # The multi-host looped include_tasks: counterpart (issue #1240).
    # Ansible's linear strategy processes the looped include for EVERY host
    # before any included task runs - one `included: <file> for host1,
    # host2 => (item=...)` line per item, then each item's loaded tasks on
    # all hosts in lockstep. Running one host's whole loop (and its included
    # tasks) before the next host started reordered side effects for
    # anything serial:/run_once:/later tasks depend on.
    private def execute_include_tasks_looped_multi(task : Task, hosts : Array(Host)) : Nil
      with_runtime_include_depth_guard("tasks") { execute_include_tasks_looped_multi_impl(task, hosts) }
    end

    private def execute_include_tasks_looped_multi_impl(task : Task, hosts : Array(Host)) : Nil
      include_display_name, include_label = render_task_display_names(task, hosts.first)
      Krikri::OutputBanner.banner("TASK [#{include_label}]")
      Krikri::ProfileTasks.record_task_start(task, include_display_name)
      print_task_path(task)

      # Same queue-time conversion as the non-looped include above: its
      # per-item `skipping:` lines must not reach the terminal first
      # (issue #2663).
      validate_throttle!(task, hosts)

      deferred = [] of DeferredInclude
      hosts.each { |host| execute_include_tasks(task, host, deferred) }
      flush_deferred_includes(deferred)
    end

    # Drains the include load results every host parked, in Ansible's own
    # display shape: one `included:` line per (file/role, item, invocation
    # vars) group listing ALL its hosts, printed before the first included
    # task runs, then each group's loaded tasks across its hosts in
    # lockstep. A host that reports the same group twice (duplicate loop
    # items) opens a SECOND group rather than merging into the first -
    # IncludedFile#add_host refuses a host it already holds, so real prints
    # two lines and runs the tasks twice.
    #
    # *print_included* is false for a static import_role:, which Ansible
    # resolves at parse time and never announces as an include - only its
    # spliced-in tasks show up, and they still run in lockstep.
    # *interleave_groups* is for that same static import: its host groups
    # are only separate loads, not separate items, so Ansible's play-level
    # task list still reaches every host with each task before moving on.
    private def group_deferred_includes(records : Array(DeferredInclude)) : Array({String, String, String?, Array(Task), Array(Host)})
      groups = [] of {String, String, String?, Array(Task), Array(Host)}
      occurrences = Hash(String, Hash(String, Int32)).new
      records.each do |record|
        identity = "#{record.path}\u0000#{record.discriminator}\u0000#{record.label.inspect}"
        per_host = occurrences[record.host.name] ||= Hash(String, Int32).new
        nth = per_host[identity]? || 0
        per_host[identity] = nth + 1
        key = "#{identity}\u0000#{nth}"

        if group = groups.find { |candidate| candidate[0] == key }
          group[4] << record.host
        else
          groups << {key, record.path, record.label, record.tasks, [record.host]}
        end
      end
      groups
    end

    private def print_deferred_included_lines(groups : Array({String, String, String?, Array(Task), Array(Host)})) : Nil
      groups.each do |group|
        suffix = group[2] ? " => (item=#{group[2]})" : ""
        puts "included: #{group[1]} for #{group[4].map(&.name).join(", ")}#{suffix}".colorize(:cyan)
      end
    end

    # A load failure (removed module, missing file, non-list tasks file, ...)
    # happens while Ansible processes the loop's include results in order, so
    # every earlier item's `included:` callback has already fired; its line
    # must print ahead of the error block. The looped multi-host caller
    # defers callbacks until after all hosts load, so emit this host's pending
    # lines now and drop its records - the host halts on the failure, and
    # Ansible never runs the earlier items' tasks for it either.
    private def flush_deferred_includes_before_load_error(deferred : Array(DeferredInclude)?, host : Host) : Nil
      return unless records = deferred
      pending = records.select { |record| record.host.name == host.name }
      return if pending.empty?
      records.reject! { |record| record.host.name == host.name }
      print_deferred_included_lines(group_deferred_includes(pending))
    end

    private def flush_deferred_includes(records : Array(DeferredInclude), print_included : Bool = true, interleave_groups : Bool = false) : Nil
      groups = group_deferred_includes(records)
      print_deferred_included_lines(groups) if print_included
      if interleave_groups && groups.size > 1
        depth = groups.max_of? { |group| group[3].size } || 0
        depth.times do |index|
          groups.each do |group|
            next unless task = group[3][index]?
            run_task_batch([task], group[4])
          end
        end
        return
      end
      groups.each { |group| run_task_batch(group[3], group[4]) }
    end

    # The `(item=...)` label for a skipped include's line, nil when the
    # line carries none. Only a PER-ITEM skip has an item to label: a skip
    # of the whole task (a plain include, or the looped include whose own
    # conditional is false before any item runs) prints real's bare
    # `skipping: [host]` line, so a `no_log:` must not invent one for it.
    # ansibleguy.linux_users' group.yml/debian group+user `include_tasks:`
    # sit under an imported file whose parent `when:` is false (issue
    # #2394: real prints six bare skip lines, this printed
    # `(item=(censored due to no_log))` for each).
    private def skipped_include_item_label(task : Task, item_label : String?, vars_context : Hash(String, JSON::Any), item_level : Bool) : String?
      return item_label unless item_level

      skipped_loop_item_censored_label(task, vars_context) || item_label
    end

    # Runs *block* inside the loop-item fact state of the include iteration
    # being processed, so a read of the loop variable trips the
    # INJECT_FACTS_AS_VARS block when the item IS a deprecated fact's own
    # value (see VarSubstitutor#emit_loop_item_fact_deprecation).
    # The loop executor pushes that state for a module task, but an
    # include's conditional and its per-item `vars:` render are evaluated
    # here, outside that frame - without this the block vanished for every
    # looped include that read its item from a `when:` clause
    # (riemers.ansible-gitlab-runner's config-runner.yml:25:7,
    # live-verified against 2.21.6, issue #2177).
    private def with_loop_item_fact_state(loop_var : String, item_tagged_paths : Array(Array(String)), & : -> T) : T forall T
      VarSubstitutor.push_loop_item_fact_state(loop_var)
      VarSubstitutor.loop_item_fact_tagged_paths = item_tagged_paths
      begin
        yield
      ensure
        VarSubstitutor.pop_loop_item_fact_state
      end
    end

    private def with_loop_item_fact_state(task : Task, item_tagged_paths : Array(Array(String)), & : -> T) : T forall T
      with_loop_item_fact_state(task.loop_var || "item", item_tagged_paths) { yield }
    end

    # Runs *block* inside the loop-item fact state a looped include_tasks:
    # handed to this loaded task, so a read of the propagated loop variable
    # in the included file warns at the reading task's own token as real
    # does (issue #3019).
    private def with_task_inherited_loop_item_fact(task : Task, & : -> T) : T forall T
      if inherited = task.inherited_loop_item_fact
        with_loop_item_fact_state(inherited[0], inherited[1]) { yield }
      else
        yield
      end
    end

    private def run_include_tasks_once(task : Task, host : Host, vars_context : Hash(String, JSON::Any), item_label : String?, defer_when_stats : Bool = false, defer_run : Bool = false, collected : Array(Array(Task))? = nil, loop_entries : Array(JSON::Any)? = nil, loop_index : Int32? = nil, deferred : Array(DeferredInclude)? = nil, item_tagged_paths : Array(Array(String)) = [] of Array(String)) : Symbol
      if task.when_condition
        begin
          when_result = with_loop_item_fact_state(task, item_tagged_paths) do
            evaluate_include_when_items(task, vars_context, host)
          end
        rescue ex : WhenEvaluationError
          # A LOOPED include's per-item when: failure must not book stats
          # here: Ansible recaps the whole looped task ONCE no matter
          # how many items' conditionals raised (round 970558,
          # arillso.repositories' looped "include subtasks repository": 3
          # item-failure lines on screen, failed=1 in the recap - krikri
          # booked failed=3). The looped caller books that single
          # aggregate from this method's false return; the non-looped
          # call site has no aggregation around it and keeps
          # swallow_when_error's own direct booking. The looped caller
          # also opts the item lines into the once-per-task [ERROR]
          # chain (emit_chain_for_item) and Ansible's loop-item dump
          # shape (loop_item: the loop var's own binding), both of
          # which real prints for a looped include and neither of
          # which the solo include path shows (issue #627).
          loop_var_name = task.loop_var || "item"
          swallow_when_error(task, host, ex, item_label: item_label, defer_stats: defer_when_stats,
            emit_chain_for_item: !item_label.nil?, loop_item: vars_context[loop_var_name]?)
          return :failed
        end

        unless when_result
          connection_host = host.name
          # One shared verdict on whether real displays this pre-keyword
          # skip at all (see ResultDisplay.skip_result_displayed?): it emits
          # the dispatch warning when the export dies, and everything real
          # only produces while RENDERING the line hangs off the same
          # answer - including the label block below.
          displayed = Krikri::ResultDisplay.skip_result_displayed?(task, item_level: !item_label.nil?, vars_context: vars_context)
          # Real labels the skipped item by resolving the loop variable's
          # name as a fresh template, so an item that IS a deprecated
          # fact's value trips that block again right before its skip line
          # - it prints the when: clause's block first, then this one
          # (live-verified vs 2.21.6; issue #1417, dzangolab.gitlab_runner's
          # looped skipped `include_tasks:`). A RUNNING include never shows
          # it: real's "included:" path drops the result's warnings. Nor
          # does a skip whose own export died, since real resolves the
          # label from the display it never reaches (issue #2384:
          # stylers.ansible-gitlab-runner's looped include under a
          # `no_log:` rendering to omit printed this block where real
          # printed only the dispatch warnings).
          emit_loop_item_label_fact_deprecation(task, item_tagged_paths, vars_context) if displayed
          # ...and so does a loop_control.label that cannot template: this
          # item's skip result reaches the callback, which prints its
          # warnings (see warn_include_item_label_failure).
          warn_include_item_label_failure(task, vars_context, host) if displayed
          shown = skipped_include_item_label(task, item_label, vars_context, defer_when_stats)
          suffix = shown ? " => (item=#{shown}) " : ""
          # A looped include's per-item skip lines drop under oneline (the
          # aggregate line carries them); a plain skip renders the bare
          # `host | SKIPPED` shape. Real's callback prints nothing either
          # when exporting this skip raises (issue #2378).
          unless (Krikri::Oneline.enabled? && item_label) || !displayed
            # Same module-keyed -v dump rule as the general task path
            # (issue #2894): include_tasks: is never debug:, so the item's
            # line carries the full cleaned skip result with its loop
            # bindings, not the debug-shaped {false_condition} dump.
            item = vars_context[task.loop_var || "item"]?
            puts Krikri::Oneline.skip_line(connection_host,
              "#{suffix}#{skipped_line_suffix_for(task, host, task.when_condition, item, task.index_var, loop_index, no_log: skipped_no_log?(task, vars_context))}").colorize(:cyan)
          end
          # defer_when_stats (the looped caller): the per-item skip must NOT
          # bump the recap per iteration - Ansible recaps a looped
          # include task ONCE, and only as skipped when EVERY iteration was
          # when:-skipped (any executed iteration makes the whole task ok).
          # konstruktoid.hardening's looped "Ensure restrict compilers access
          # via DNF post-transaction-actions Plugin" (when:-gated on RedHat,
          # so every item skips on Debian) previously booked one skipped per
          # item: recap skipped=110 where Ansible says 101 (rounds 999040/
          # 999050). The looped caller books the single aggregate.
          @results[host.name]["skipped"] += 1 unless defer_when_stats
          # The skip registers too (issue #888): a looped caller collects
          # the entry for its aggregate instead of registering here.
          if entries = loop_entries
            if item = vars_context[task.loop_var || "item"]?
              entries << include_loop_skip_entry(task, item, loop_index || 0)
            end
          else
            register_skip_result(task, host)
          end
          return :skipped
        end
      end

      # run_once:/check_mode:/diff: are post-validated for a dynamic
      # include_tasks: statement exactly as the include_role: path does
      # (see run_include_role_once): a real Task in ansible, so an
      # unconvertible value fails the include statement itself, after its
      # conditional passed and before the file is loaded (live-verified vs
      # 2.21.6, issue #1467).
      if result = include_keyword_failure(task, host, vars_context)
        replay_include_statement_readings(host)
        if item_label
          # Same looped shape as run_include_role_once's own keyword branch:
          # one `failed: [host] (item=X) => {...}` line per item, with the
          # single loop-level booking left to the caller (issue #1499).
          finish_single_task(task, host, result, vars_context: vars_context,
            item_label: item_label, loop_item: vars_context[task.loop_var || "item"]?,
            loop_var_name: task.loop_var, defer_stats: true)
          return :failed_keyword
        end
        finish_single_task(task, host, result, vars_context: vars_context)
        return :failed
      end

      # The include itself counts as one `ok` in the recap - but only
      # once the included file actually loads. The credit used to sit
      # right here, before any load attempt, so a load-time failure
      # booked failed= (fail_include below) ON TOP of the already-credited
      # ok=: buluma.tomcat (round 979000) has instance.yml pull in
      # buluma.service via import_role:, and with that dependency role
      # not installed Ansible recaps the include task as failed
      # only (ok=45 failed=1) while krikri recapped ok=46 failed=1.
      # Verified live against ansible-core 2.19.11 with a minimal
      # include_tasks: -> import_role: missing-role repro.
      # A host halted by an EARLIER loop iteration's included tasks (the
      # looped branch in #execute_include_tasks): Ansible registers
      # every loop iteration's include before any included task executes
      # (all the "included:" lines print first, then the included tasks run
      # in order - pluggero.upgrade round 601548), so this iteration's
      # registration still counts `ok` - but its file must NOT be loaded.
      # Loading it anyway meant a load-time failure in a LATER iteration's
      # file (03_reboot.yml's unimplemented ansible.windows.win_reboot
      # raising UnresolvedModuleError) surfaced as a SECOND failed= entry
      # after the host had already failed, recapping failed=2 where
      # Ansible - whose own module resolution never errors there - recaps
      # failed=1 with only the original task's error.
      if @halted_hosts.includes?(host.name)
        @results[host.name]["ok"] += 1
        return :ok
      end

      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      ResultDisplay.begin_deferred_fact_deprecations
      file_rel = begin
        with_include_tasks_path_site(task) do
          substitutor.substitute(task.include_file.as(String), strict: true)
        end
      rescue ex : UndefinedVariableError
        # Same undefined-path failure shape as the batched include path
        # above (live-verified vs 2.19.11). Returns :ok because the
        # failure's stats are booked inside the helper - the looped
        # caller aggregates a :failed return into a SECOND booking. A
        # failed include's result shows what it captured, readings
        # included, so they print here.
        hold_include_statement_readings(host)
        fail_include_tasks_undefined_var(task, host, ex)
        return :ok
      rescue ex
        ResultDisplay.finish_deferred_fact_deprecations(flush: true)
        raise ex
      end
      # Held-back readings of this include's own path render (see the
      # batched path's own note): parked with the `when:` clause's, to be
      # replayed at this include's failure display points and dropped once
      # the include runs.
      hold_include_statement_readings(host)
      raise_include_tasks_non_string_file_crash(task) if task.include_file_native
      resolved_path = PlaybookParser.resolve_include_path(file_rel, task.include_file_dir.as(String), File.expand_path(@playbook_dir))

      unless File.exists?(resolved_path)
        flush_deferred_includes_before_load_error(deferred, host)
        fail_include_tasks_file_not_found(task, host, resolved_path, print_lines: !task_has_loop?(task))
        return :ok
      end

      text = Vault.maybe_decrypt(File.read(resolved_path))
      UnsafeValues.mark_yaml_text(text, resolved_path)
      yaml = begin
        YAML.parse(text)
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(resolved_path, text, ex)
      end
      # A comment-only (or entirely blank) tasks file - see the batched
      # #execute_include_tasks_multi path's identical check for why this
      # can't be folded into the `unless yaml.as_a?` check below. Zero
      # tasks is a *successful* include: the include task itself still
      # counts `ok`.
      if yaml.raw.nil?
        @results[host.name]["ok"] += 1
        # A zero-task file still registered the include, so v2_playbook_on
        # _include fires (pgvillage.linux, #308) - with the looped include
        # per-iteration suffix when one applies, matching the successful
        # parse below. A looped caller has nothing to defer here, so it
        # just gets :ok back.
        # The included: line censors on the raw no_log keyword (any
        # templated value) for a looped iteration, and on the resolved one
        # even with no loop item at all - included_line_item_label.
        included_label = included_line_item_label(task, item_label, included_line_label_value(task, item_label, vars_context), vars_context)
        if collector = deferred
          item_discriminator = vars_context[task.loop_var || "item"]?.try(&.to_json) || ""
          collector << DeferredInclude.new(host, resolved_path, included_label, item_discriminator, [] of Task)
        else
          suffix = included_label ? " => (item=#{included_label})" : ""
          puts "included: #{resolved_path} for #{host.name}#{suffix}".colorize(:cyan)
        end
        drop_include_statement_readings(host)
        # The zero-task include still registers (issue #888).
        if entries = loop_entries
          if item = vars_context[task.loop_var || "item"]?
            entries << include_loop_success_entry(task, item, loop_index || 0)
          end
        else
          register_include_result(task, host)
        end
        return :ok
      end
      unless yaml.as_a?
        flush_deferred_includes_before_load_error(deferred, host)
        fail_include_non_list(task, host, resolved_path)
        return :ok
      end

      inherited = include_inherited_play(task)
      included_tasks = PlaybookParser.parse_tasks(yaml.as_a, inherited, "task in included #{resolved_path}", File.dirname(resolved_path), include_parse_vars(task), role_path: task.role_path, playbook_dir: @playbook_dir, source_file: File.expand_path(resolved_path), source_map: YamlSourceMap.scan(text))

      apply_include_attrs(task, included_tasks)

      # Role context (role_name/defaults/vars/dirs) must reach the
      # included tasks on THIS path too: an include_tasks: inside a role
      # executed for a single host (or --forks 1) never ran
      # propagate_role_context, so the included tasks - and everything
      # nested inside them, e.g. a block's children - had no role_name,
      # and their banners lost the "role : " prefix (0x0i.systemd's
      # skipped "Broadcast uninstall signal"/"Flush handlers"; same
      # shape in kyl191.openvpn). The multi-host include path
      # (execute_include_tasks_multi) already propagates - this mirrors
      # it.
      propagate_role_context(task, included_tasks)

      # Propagate this iteration's loop `item` and the include statement's
      # own vars: into each included task's own scope: run_task_list ->
      # execute_task rebuilds a fresh vars_context per task from scratch
      # (play/host/registered/task vars), which wouldn't otherwise see
      # either of these.
      propagate_include_task_vars(task, included_tasks)

      # This iteration's item and index reach each included task's own
      # scope through the one shared binder - the include statement's own
      # vars:/name still render against vars_context directly.
      propagate_include_loop_binding(task, vars_context, included_tasks, item_tagged_paths)
      # NOTE: the included tasks' own `name:` strings are deliberately NOT
      # pre-substituted here anymore. The old eager pass baked every name
      # once at include-entry time, against a context that had this
      # iteration's `item` but none of the FACTS the included file's own
      # earlier tasks go on to set (systemli.apt_repositories' repo.yml:
      # "Add key by content for {{ _name }}", where `_name` comes from two
      # set_fact: tasks earlier in the SAME iteration) - every such name
      # baked to a permanent "... for undefined" banner, while the same
      # task's params rendered fine. Banners now render lazily at print
      # time (render_task_name_for_display -> build_vars_context), which
      # sees both the threaded `item`/loop_var (into task.vars, just above)
      # and any facts set mid-iteration - matching Ansible, which
      # templates each task's name at ITS OWN task-start with current
      # task_vars (verified live against ansible-core 2.19.4).

      # Propagate the *role* context (defaults/vars/dirs) into each included
      # task. Included files - especially a role's task files like
      # dev-sec os_hardening's hardening.yml - gate their own imports on
      # role-default variables (e.g. `when: os_auditd_enabled | bool`).
      # Without this, an include_tasks: inside a role produced tasks with no
      # role_defaults, so every one of those gates resolved as undefined
      # (false) and the whole role silently skipped. Mirror the way `vars:`
      # and `item` are threaded through above. role_defaults/role_vars here
      # carry the *role's* own scope (not the include statement's inline
      # vars:, which is handled above), matching Ansible where an
      # included file shares the enclosing role's defaults/vars.
      propagate_role_context(task, included_tasks)

      # Tag selection over the run-time-loaded tasks - see
      # #filter_runtime_loaded.
      included_tasks = filter_runtime_loaded(included_tasks, task)

      # The include itself counts as one `ok` in the recap, matching
      # Ansible and the non-looped branch's history (robertdebock.
      # openvpn undercounted by exactly 1) - but only now that parsing
      # has succeeded, so a load-time failure recaps as failed only
      # (see the halted-host comment above for the round 979000
      # buluma.tomcat case that moved this credit here).
      @results[host.name]["ok"] += 1

      # Ansible's v2_playbook_on_include line: `included: <path> for
      # <host>` (plus ` => (item=...)` for a looped include). Printed
      # after the load succeeds, before any included task runs.
      connection_names = [host.name]
      included_label = included_line_item_label(task, item_label, included_line_label_value(task, item_label, vars_context), vars_context)
      if collector = deferred
        # Real groups results on the whole loop item, not just its display
        # label (IncludedFile carries the loop binding in its special
        # vars), so two items that only LOOK alike must stay separate
        # groups - and the item is baked into the loaded tasks, so only
        # hosts with an identical one can share a list.
        item_discriminator = vars_context[task.loop_var || "item"]?.try(&.to_json) || ""
        collector << DeferredInclude.new(host, resolved_path, included_label, item_discriminator, included_tasks)
      else
        suffix = included_label ? " => (item=#{included_label})" : ""
        puts "included: #{resolved_path} for #{connection_names.join(", ")}#{suffix}".colorize(:cyan)
      end
      drop_include_statement_readings(host)
      # The successful include registers its result here (issue #888) - a
      # looped caller collects the entry for its aggregate instead.
      if entries = loop_entries
        if item = vars_context[task.loop_var || "item"]?
          entries << include_loop_success_entry(task, item, loop_index || 0)
        end
      else
        register_include_result(task, host)
      end

      # The multi-host looped caller runs the parked list itself, once
      # every host's statement has reported (see flush_deferred_includes).
      return :ok if deferred

      if defer_run
        collected.try(&.push(included_tasks))
        return :ok
      end

      run_task_list(included_tasks, host)
      :ok
    rescue ex : HandlerNotFoundError
      # Same as the batched include path above - see there.
      raise ex
    rescue ex : MetaWhenFatalError
      # Same whole-run abort bypass as the batched path above (see
      # meta_when_fatal).
      raise ex
    rescue ex : RemovedModuleError
      # Same as the batched include path's removed-module rescue above -
      # a tombstone-removed module reached at RUN time through the
      # included file is the include task's own fatal failure in Ansible
      # ([ERROR]+Origin block on STDOUT, failed=1, play halts for the
      # host, rc=2), not a "Failed to load included tasks" degradation.
      # This path only ever serves LOOPED includes (the no-loop case
      # dispatches to execute_include_tasks_multi before any host runs),
      # and a looped include's load failure prints just the error block in
      # Ansible - no per-item fatal: line - so keep the same looped rule
      # fail_include_not_found applies.
      flush_deferred_includes_before_load_error(deferred, host)
      fail_include_removed_module(task, [host], ex, print_lines: !task_has_loop?(task))
      :ok
    rescue ex : RemovedActionError
      # Same as the batched include path's removed-`include:` rescue - the
      # include task's own fatal failure in Ansible (one [ERROR]+Origin
      # block, then a changed+msg fatal: line), not a "Failed to load
      # included tasks" degradation. Same looped rule as the
      # RemovedModuleError rescue above: this path only serves looped
      # includes, and a looped include's load failure prints no per-item
      # fatal: line.
      flush_deferred_includes_before_load_error(deferred, host)
      fail_include_removed_module(task, [host], ex, print_lines: !task_has_loop?(task))
      :ok
    rescue ex : RoleNotFoundError
      # Same include-task-fatal shape as the batched include path's
      # role-not-found rescue above (the single-host path handles the
      # looped/deferred cases the batched one cannot) - not a "Failed to
      # load included tasks" degradation.
      flush_deferred_includes_before_load_error(deferred, host)
      fail_include_not_found(task, [host], ex)
      :ok
    rescue ex : IncludeTasksNonStringFileError
      # Same whole-run abort bypass: real's uncaught strategy-side
      # TypeError takes the run down from a looped include too, never a
      # per-item degradation.
      raise ex
    rescue ex
      WholeRunLoadRefusal.rethrow(ex)
      flush_deferred_includes_before_load_error(deferred, host)
      fail_include(task, host, "Failed to load included tasks: #{ex.message}")
      :ok
    end

    private def fail_include(task : Task, host : Host, message : String) : Nil
      replay_include_statement_readings(host)
      connection_host = host.name
      puts "failed: [#{connection_host}]".colorize(:red)
      puts "  #{message}".colorize(:red)
      # Same ignore_errors: stats fix as finish_include_vars_failure -
      # a broken include_tasks:/include_role:/import_* (missing file,
      # bad YAML shape, load error) under ignore_errors: counts as
      # ok+ignored, not failed, matching Ansible. halt_if_failed
      # already correctly skips halting under ignore_errors: - this
      # method's own stats increment never did.
      if task.ignore_errors?
        @results[host.name]["ok"] += 1
        @results[host.name]["ignored"] += 1
      else
        @results[host.name]["failed"] += 1
        @strategy_include_failures[host.name] += 1
      end
      halt_if_failed(task, host, true)
    end

    # An included tasks file that parses to a non-list value: real's
    # _load_included_file raises `AnsibleError("included task files must
    # contain a list of tasks", obj=data)`, which the default callback renders
    # as its own "[ERROR]:" event on STDOUT with the file's first source line
    # as the Origin context, followed by the familiar fatal result carrying
    # only changed+msg (live-verified vs 2.21.6). The failure is booked
    # regardless of ignore_errors: - the strategy marks the host failed
    # outside task-result processing, so an `ignore_errors: true` include
    # still ends the run with failed=1 (live-verified vs 2.21.6). The include
    # statement's own result is registered first, because in real that
    # (successful) task result exists before the load failure is raised - a
    # surrounding block's rescue: can therefore read the variable.
    private def fail_include_non_list(task : Task, host : Host, resolved_path : String) : Nil
      replay_include_statement_readings(host)
      message = "included task files must contain a list of tasks"
      ErrorBlock.emit(ErrorBlock::Node.new(message, source_context: ErrorBlock.origin_context(resolved_path, 1, 1)))
      register_include_result(task, host)
      connection_host = host.name
      delegate_target = delegate_display_target(task, host)
      fatal_host_label = delegate_target ? "#{connection_host} -> #{delegate_target}" : connection_host
      puts "fatal: [#{fatal_host_label}]: FAILED! => {\"changed\": false, \"msg\": #{message.to_json}}".colorize(:red)
      @results[host.name]["failed"] += 1
      @strategy_include_failures[host.name] += 1
      halt_if_failed(task, host, true, force_halt: true)
    end

    # include_tasks: whose path template references an undefined variable -
    # the ordinary finalization-failure shape (ignore_errors: applies, the
    # host halts only when the failure stands), unlike the missing-file
    # failure below whose ignore_errors: never applies.
    private def fail_include_tasks_undefined_var(task : Task, host : Host, ex : UndefinedVariableError) : Nil
      replay_include_statement_readings(host)
      # include_tasks is free-form, so its failing arg is always
      # _raw_params - the same key convention the include_vars path's
      # undefined branch uses.
      wrapped = UndefinedVariableError.new("Error while resolving value for '_raw_params': #{ex.message}")
      emit_finalization_error_block(task, wrapped, host)
      result = finalization_failure_json(wrapped, task)
      if register_name = task.register
        register_result(host, register_name, result) unless register_name.empty?
      end
      ResultDisplay.display_result(host, result, @diff_mode, ignore_errors: task.ignore_errors?, module_name: task.module_name, delegate_target: delegate_display_target(task, host), source_task: task)
      if task.ignore_errors?
        @results[host.name]["ok"] += 1
        @results[host.name]["ignored"] += 1
      else
        @results[host.name]["failed"] += 1
      end
      halt_if_failed(task, host, true)
    end

    # include_tasks: whose file resolves nowhere at run time -
    # ansible-core 2.21's own fatal include shape (live-verified vs
    # 2.21.6): the DataLoader's AnsibleFileNotFound is a TASK failure, so
    # the default callback's `_handle_exception` renders its event on
    # STDOUT (`display_failed_stderr` defaults to False) as ONE
    # "[ERROR]:" line folding the chained OSError and the help text in,
    # and the result dump carries only changed+msg - the brief message,
    # head and OSError joined with ": ", no help text and no `include`
    # key. The task counts as failed only - ignore_errors: does NOT
    # apply (live-verified: failed=1 ignored=0 with ignore_errors: true)
    # - and the play halts for the host (rc=2).
    # print_lines=false skips only the stdout fatal/FAILED! line: a LOOPED
    # include_tasks: whose file is missing prints just the error block per
    # item in Ansible (no fatal: line per item, live-verified vs 2.21.6),
    # while the failed count and the unconditional halt are unchanged.
    private def fail_include_tasks_file_not_found(task : Task, host : Host, resolved_path : String, print_lines : Bool = true) : Nil
      replay_include_statement_readings(host)
      node = ErrorBlock::Node.new(
        "Unable to retrieve file contents. #{NeedleLookup.not_found_message(resolved_path, [] of String)}",
        help_text: "If you are using a module and expect the file to exist on the remote, see the remote_src option.")
      node.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("[Errno 2] No such file or directory: '#{resolved_path}'"))
      ErrorBlock.emit(node)
      message = ErrorBlock.brief_message(node)
      connection_host = host.name
      if print_lines
        if Krikri::Oneline.enabled?
          puts "#{connection_host} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse({"changed" => false, "msg" => message}.to_json))}".colorize(:red)
        else
          delegate_target = delegate_display_target(task, host)
          fatal_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : connection_host
          puts "fatal: [#{fatal_host_label}]: FAILED! => {\"changed\": false, \"msg\": #{message.to_json}}".colorize(:red)
        end
      end
      # The include statement's own (successful) result is registered before
      # the loader's failure, so a surrounding block's rescue: can read it -
      # real registers {changed: false, failed: false} (live-verified vs
      # 2.21.6), the same result a running include gets.
      register_include_result(task, host)
      @results[host.name]["failed"] += 1
      @strategy_include_failures[host.name] += 1
      halt_if_failed(task, host, true, force_halt: true)
    end

    # include_tasks: whose file: was written as a non-string YAML literal
    # (`file: 32`) - real's uncaught path_dwim TypeError at include-result
    # processing time (see Krikri::IncludeTasksNonStringFileError). The
    # crash fires after the TASK banner (it happens mid-strategy in real)
    # and before any path resolution - whatever file the stringified value
    # would have resolved to (issue #1125). The strategy-side traceback
    # frame names the plugin the play actually ran, so a free/host_pinned
    # play prints free.py's own frame instead of linear.py's (issue #1783).
    private def raise_include_tasks_non_string_file_crash(task : Task) : Nil
      return unless native = task.include_file_native
      type_name = case native.raw
                  when Int64   then "_AnsibleTaggedInt"
                  when Float64 then "_AnsibleTaggedFloat"
                  else              "bool"
                  end
      raise Krikri::IncludeTasksNonStringFileError.new(
        Krikri::PlaybookParser.include_tasks_non_string_file_crash_render(type_name, free_strategy?))
    end

    # include_role: whose named role resolves nowhere - Ansible's
    # own fatal shape (live-verified vs 2.21.6, both from a play task
    # and from inside a role's own tasks): the loader's AnsibleError is
    # the TASK RESULT's own exception, so the callback prints the
    # "[ERROR]: The role 'x' was not found in: <search paths>" block on
    # STDOUT (its `display_failed_stderr` option defaults to false),
    # ahead of the fatal line, with an Origin pointing at the role-name
    # VALUE; the task result line is the two-key fatal dump carrying the
    # message under "msg", the task counts as failed only, and the play
    # halts for that host UNCONDITIONALLY - ignore_errors: does not apply
    # to a role-resolution failure (real: `failed=1 ignored=0`, the next
    # task never runs, rc=2), unlike every ordinary module failure.
    # looped include_role: whose named role resolves nowhere - Ansible
    # prints NO fatal: line per failing item, only the
    # "[ERROR]: The role 'x' was not found in:" block per item on STDOUT
    # (live-verified vs 2.21.6), whose Origin points at that loop
    # item's own YAML position when the name is exactly the loop
    # variable - the failed count and the unconditional halt are the
    # same as the single-role case below. A <subdir>_from: name the role
    # does not have fails the role compile inside real's
    # Role._load_role_yaml, which the include statement reports as its own
    # fatal result: the plain "[ERROR]: Could not find specified file in
    # role: <subdir>/<name>" line with NO Origin block (the loader has no
    # source position to attach), then the fatal line - or, for a LOOPED
    # include, only the per-item [ERROR] lines, because real's default
    # callback rebuilds that loop result from the exception (no "results"
    # key) and so never prints the item dump. The play halts for the host
    # unconditionally and ignore_errors: does not apply, exactly like the
    # role-not-found case (live-verified vs 2.21.6, issue #2566).
    private def fail_include_role_from_file_missing(task : Task, host : Host, message : String) : Nil
      replay_include_statement_readings(host)
      connection_host = host.name
      ErrorBlock.emit(ErrorBlock::Node.new(message))
      unless task_has_loop?(task)
        delegate_target = delegate_display_target(task, host)
        fatal_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : connection_host
        puts "fatal: [#{fatal_host_label}]: FAILED! => {\"changed\": false, \"msg\": #{message.to_json}}".colorize(:red)
      end
      @results[host.name]["failed"] += 1
      halt_if_failed(task, host, true, force_halt: true)
    end

    private def fail_include_role_not_found(task : Task, host : Host, message : String, loop_index : Int32? = nil, lineage_origin : {String, Int32, Int32}? = nil, render : String? = nil) : Nil
      replay_include_statement_readings(host)
      connection_host = host.name
      if render
        # The role itself resolved, so the raise came from inside its load -
        # a missing meta/main.yml dependency or a static import_role: in its
        # own tasks. Real pins such a raise where it happened (the loader
        # already rendered it from the declaring file's source map), not at
        # this include statement (live-verified vs 2.21.6, issue #2417).
        ErrorBlock.emit_rendered(render)
      else
        emit_include_role_not_found_node(task, message, loop_index, lineage_origin)
      end
      if Krikri::Oneline.enabled?
        puts "#{connection_host} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse({"changed" => false, "msg" => message}.to_json))}".colorize(:red)
      elsif !task_has_loop?(task)
        delegate_target = delegate_display_target(task, host)
        fatal_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : connection_host
        puts "fatal: [#{fatal_host_label}]: FAILED! => {\"changed\": false, \"msg\": #{message.to_json}}".colorize(:red)
      end
      @results[host.name]["failed"] += 1
      halt_if_failed(task, host, true, force_halt: true)
    end

    # The "[ERROR]: The role 'x' was not found in: ..." block at the Origin
    # this include statement itself pins: the failing loop item, a templated
    # name's value lineage, or the name value.
    private def emit_include_role_not_found_node(task : Task, message : String, loop_index : Int32?, lineage_origin : {String, Int32, Int32}?) : Nil
      # Real points the looped case's Origin at the failing ITEM's own
      # position - but only when the role name is exactly the loop
      # variable reference; any other name keeps the name-value Origin.
      loop_item_origin = nil
      if task_has_loop?(task) && (idx = loop_index) && (raw_name = task.include_role_name)
        loop_var = task.loop_var || "item"
        if raw_name =~ /\A\{\{\s*#{Regex.escape(loop_var)}\s*\}\}\z/
          loop_item_origin = task.include_role_loop_item_origins.try(&.[idx]?)
        end
      end
      # A TEMPLATED non-loop name resolved through a pure variable-access
      # chain keeps real's value lineage (see
      # templated_value_lineage_origin): the Origin points at the resolved
      # value's own defining position, in ITS file - not at the include
      # task's name value. nil lineage (literal name, tag-destroying
      # expression, unattributable chain) keeps the name-value Origin.
      if loop_item_origin
        origin_pos, origin_file = loop_item_origin, task.source_file
      elsif lineage_origin
        origin_pos, origin_file = {lineage_origin[1], lineage_origin[2]}, lineage_origin[0]
      else
        origin_pos, origin_file = task.include_role_name_origin, task.source_file
      end
      node = if origin_pos && origin_file
               ErrorBlock::Node.new(message,
                 source_context: ErrorBlock.origin_context(origin_file, origin_pos[0], origin_pos[1]))
             else
               ErrorBlock::Node.new(message)
             end
      ErrorBlock.emit(node)
    end

    # A DYNAMIC include_role: whose name/role: value is present but not a
    # string dies INSIDE Ansible's role resolution - RoleInclude.load's
    # "Invalid role definition." (role/include.py), the same check the
    # static import_role: form refuses the whole playbook at load time
    # for (issue #761, live-verified vs 2.19.11). The exception escapes
    # the task executor entirely, so NOTHING prints after the task
    # banner - no fatal: line, no recap, ignore_errors: never applies
    # (the task never produces a result) - and the run exits 4. The
    # Origin points at the name VALUE like the role-not-found block
    # above; a bool value is untagged in real (no source position),
    # rendering "Origin: <unknown>" plus the value's Python repr
    # ("True"), while every tagged value (int/float/list) renders the
    # Origin block at its own source position.
    private def fail_include_role_invalid_definition(task : Task, host : Host, raw_name : JSON::Any) : Nil
      replay_include_statement_readings(host)
      unknown_context = "Origin: <unknown>\n\n#{python_repr(raw_name)}"
      source_context = if raw_name.raw.is_a?(Bool)
                         unknown_context
                       elsif (origin_pos = task.include_role_name_origin) && (source_file = task.source_file)
                         ErrorBlock.origin_context(source_file, origin_pos[0], origin_pos[1])
                       else
                         unknown_context
                       end
      ErrorBlock.emit_stderr(ErrorBlock::Node.new("Invalid role definition.", source_context: source_context))
      # Same Process.exit reasoning as the invalid-host-name abort
      # (executor_task_exec.cr): this runs inside the executor's per-task
      # paths, which swallow `exit`'s ExitException; both streams are
      # flushed explicitly first.
      STDOUT.flush
      STDERR.flush
      Process.exit(4)
    end

    # A tombstone-removed module or a removed bare `include:` reached at
    # RUN time through include_tasks:/include_role: is the include task's
    # own fatal failure in Ansible (live-verified vs 2.21.6): one
    # [ERROR]+Origin block on STDOUT even with several hosts, then one
    # fatal: line per host carrying only changed+msg - failed=1 in the
    # recap, the play halts for that host, ignore_errors does NOT apply
    # (rc=2).
    private def fail_include_removed_module(task : Task, hosts : Array(Host), ex : RemovedModuleError | RemovedActionError, print_lines : Bool = true) : Nil
      replay_include_statement_readings(hosts)
      emit_include_removed_module_block(ex)
      emit_include_fatal_lines(task, hosts, ex.message || "", print_lines: print_lines)
    end

    # The per-host half of an include task's own fatal failure: one
    # `fatal:` line per host with real's two-key changed+msg dump, failed=1
    # in the recap, and the play halts for that host UNCONDITIONALLY -
    # ignore_errors: does not apply (rc=2). Shared by the removed-module
    # and role-not-found flavors.
    # print_lines=false skips only the stdout fatal/FAILED! lines - a
    # LOOPED include_tasks: loading a file with a static import_role:
    # naming a missing role prints just the error block per item in
    # Ansible (no fatal: line per item, live-verified vs 2.21.6), while
    # the failed count and the unconditional halt are unchanged.
    private def emit_include_fatal_lines(task : Task, hosts : Array(Host), message : String, print_lines : Bool = true) : Nil
      hosts.each do |host|
        if print_lines
          if Krikri::Oneline.enabled?
            puts "#{host.name} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse({"changed" => false, "msg" => message}.to_json))}".colorize(:red)
          else
            delegate_target = delegate_display_target(task, host)
            fatal_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
            puts "fatal: [#{fatal_host_label}]: FAILED! => {\"changed\": false, \"msg\": #{message.to_json}}".colorize(:red)
          end
        end
        @results[host.name]["failed"] += 1
        @strategy_include_failures[host.name] += 1
        halt_if_failed(task, host, true, force_halt: true)
      end
    end

    # Real prints the block once, straight after the task banner and ahead
    # of the fatal line, on STDOUT: it is the task result's own exception
    # block, and display_failed_stderr defaults to false (live-verified vs
    # 2.21.6). 2.19's stderr three-message "<<< caused by >>>" chain is
    # gone - the message appears exactly once, then the Origin block.
    private def emit_include_removed_module_block(ex : RemovedModuleError | RemovedActionError) : Nil
      if render = ex.render
        ErrorBlock.emit_rendered(render)
      else
        ErrorBlock.emit(ErrorBlock::Node.new(ex.message || "module has been removed"))
      end
    end

    # An import_role: inside an include_tasks:-loaded file naming a role
    # that resolves nowhere is the include task's own fatal failure in
    # Ansible (issue #1570, live-verified vs 2.21.6, roles/r3 include_tasks:
    # sub/x.yml -> import_role: nonexistent.role): the loader's
    # RoleNotFoundError is the task RESULT's own exception, so the callback
    # writes its single-message "[ERROR]: ..." + Origin block to STDOUT
    # ahead of the fatal line, which carries the message under "msg" - not
    # the 2.19-era wrapped three-message STDERR block or the
    # include_tasks two-key dump, and not the "Failed to load included
    # tasks" degradation the generic rescue used to give it.
    private def fail_include_not_found(task : Task, hosts : Array(Host), ex : RoleNotFoundError) : Nil
      replay_include_statement_readings(hosts)
      if render = ex.render
        ErrorBlock.emit_rendered(render)
      else
        ErrorBlock.emit(ErrorBlock::Node.new(ex.message || "role not found"))
      end
      # looped include: a static import_role: naming a missing role
      # inside a looped include_tasks:-loaded file prints the error block
      # per item but NO per-host fatal: line in Ansible (live-verified vs
      # 2.21.6) - the failed count and halt stay.
      emit_include_fatal_lines(task, hosts, ex.message || "", print_lines: !task_has_loop?(task))
    end

    # include_role:'s removed-module fatal carries the same changed+msg
    # dump as include_tasks:'s (live-verified vs 2.21.6); no "Failed to
    # load" text either.
    private def fail_include_role_removed_module(task : Task, host : Host, ex : RemovedModuleError) : Nil
      replay_include_statement_readings(host)
      emit_include_removed_module_block(ex)
      connection_host = host.name
      message = ex.message || ""
      if Krikri::Oneline.enabled?
        puts "#{connection_host} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse({"changed" => false, "msg" => message}.to_json))}".colorize(:red)
      else
        delegate_target = delegate_display_target(task, host)
        fatal_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : connection_host
        puts "fatal: [#{fatal_host_label}]: FAILED! => {\"changed\": false, \"msg\": #{message.to_json}}".colorize(:red)
      end
      @results[host.name]["failed"] += 1
      halt_if_failed(task, host, true, force_halt: true)
    end

    # include_role:'s own boolean keyword (public/allow_duplicates/
    # rolespec_validate/rescuable) whose value is not convertible to a Python bool.
    # Ansible 2.19.11 (live-verified): this is an ORDINARY task failure, not
    # a role-resolution failure - the three-link chain ("Task failed." ->
    # "Error processing keyword 'x'." -> "The value 'v' could not be
    # converted to 'bool'.") prints on stdout, the task result is the
    # two-key fatal dump, ignore_errors: DOES apply, and the play halts
    # for that host like any other failed task (rc=2).
    private def fail_include_role_bool_keyword(task : Task, host : Host, failure : RoleBoolKeywords::Failure, item_label : String?) : Nil
      replay_include_statement_readings(host)
      ignore_errors = resolve_task_ignore_errors(task, host: host)
      if ignore_errors
        @results[host.name]["ok"] += 1
        @results[host.name]["ignored"] += 1
      else
        @results[host.name]["failed"] += 1
      end

      task_origin = if path = task.source_file
                      if task.source_line > 0
                        ErrorBlock.origin_context(path, task.source_line, task.source_col > 0 ? task.source_col : nil)
                      end
                    end
      value_origin = if pos = failure.origin
                       task.source_file.try { |source_path| ErrorBlock.origin_context(source_path, pos[0], pos[1]) }
                     end
      if task_origin && !Krikri::Oneline.enabled?
        keyword = ErrorBlock.keyword_chain(failure.keyword, failure.conversion_message, value_origin, value_origin)
        ErrorBlock.emit(ErrorBlock::Node.new("Task failed.", source_context: task_origin)
          .with_chain(ErrorBlock::DIRECT_CAUSE, true, keyword))
      end

      connection_host = host.name
      delegate_target = delegate_display_target(task, host)
      fatal_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : connection_host
      brief = "Task failed: #{failure.brief}"
      # Real registers the failed result like any other task failure
      # (live-verified vs 2.21.6: {changed, failed, exception, msg}), so a
      # later `when: reg is succeeded` skips instead of failing on an
      # undefined var (issue #1275). register_result backfills the
      # `exception` placeholder and ansible's key order.
      if register_name = task.register
        unless register_name.empty?
          register_result(host, register_name, JSON::Any.new({
            "changed" => JSON::Any.new(false),
            "failed"  => JSON::Any.new(true),
            "msg"     => JSON::Any.new(brief),
          } of String => JSON::Any))
        end
      end
      if Krikri::Oneline.enabled?
        # The [ERROR] chain block and the fatal:/failed: shape are
        # default-callback output; oneline renders the exception line
        # plus the FAILED! dump instead.
        puts Krikri::Oneline.exception_line("(traceback unavailable)").colorize(:red)
        puts "#{connection_host} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse({"changed" => false, "msg" => brief}.to_json))}".colorize(:red)
      elsif item_label
        puts "failed: [#{fatal_host_label}] (item=#{item_label}) => {\"changed\": false, \"msg\": #{brief.to_json}}".colorize(:red)
      else
        puts "fatal: [#{fatal_host_label}]: FAILED! => {\"changed\": false, \"msg\": #{brief.to_json}}".colorize(:red)
      end
      puts "...ignoring".colorize(:red) if ignore_errors && !Krikri::Oneline.enabled?
      halt_if_failed(task, host, true)
    end

    # ansible-core finalizes a DYNAMIC include_role:'s args BEFORE it
    # resolves the role, walking them in SORTED key order
    # (TaskArgsChainTemplar#keys is `sorted(set(...))` in
    # _internal/_templating/_chain_templar.py). So a statement whose
    # `name:` and `defaults_from:` both template from undefined vars
    # reports `defaults_from` first - not the `name:` this engine used to
    # render and immediately hand to the role loader, which turned the
    # same task into "The role 'undefined' was not found in: ..."
    # (live-verified vs 2.21.6 on ansible-network.cloud_vpn's
    # load_responder_defaults.yaml, issue #2233).
    #
    # Only a DYNAMIC include finalizes args at run time: a static
    # import_role: is expanded at parse time (post_validate_attribute's
    # statically_loaded exemption), so its args never reach this path.
    private def include_role_args_finalization_failure(task : Task, substitutor : VarSubstitutor) : UndefinedVariableError?
      return nil unless (args = task.include_role_args)
      args.keys.sort!.each do |key|
        # Only a templated STRING arg can fail here. A non-string value (a
        # bool keyword, a null) fails in its own attribute conversion
        # instead, exactly like real.
        next unless (value = args[key].as_s?)
        next unless value.includes?("{{") || value.includes?("{%")
        begin
          substitutor.substitute(value, strict: true)
        rescue e : UndefinedVariableError
          # An arg whose own variable value fails is already wrapped with
          # that value's param context; keep it.
          return e if e.message.try(&.starts_with?("Error while resolving value for"))
          detail = e.is_a?(PlusMinusOperandError) ? e.template_text : e.message.to_s
          return resolving_value_error(key, detail, e)
        rescue e : VariableSubstitutor::FilterEngine::FilterFailureError
          # A filter that ran and failed keeps its own message (only an
          # unresolvable filter NAME gets the syntax-error wording).
          return resolving_value_error(key, e.message.to_s, e)
        rescue e : VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError
          return resolving_value_error(key, TemplateSyntaxErrorText.wrap(e.message.to_s), e)
        rescue e
          # ChainTemplar wraps ANY exception raised while templating an arg
          # as "Error while resolving value for 'key'", so a lookup or
          # plugin runtime failure takes this same chain.
          return resolving_value_error(key, e.message.to_s, e)
        end
      end
      nil
    end

    # Runs an include_role: task - the dynamic counterpart to a roles:
    # list entry. Task-level keywords (when:/tags:/loop:) apply to the
    # include_role statement itself, same as include_tasks.
    # meta: clear_facts - drops this host's gathered facts. Under
    # --gathering smart that's the escape hatch: @facts is the shared
    # run-scoped store, so emptying this host's entry makes the *next*
    # play's gather_facts_for_all_hosts see it as ungathered and query it
    # again. Under the default implicit mode every play re-gathers
    # anyway, so this just clears facts for the remainder of this play.
    #
    # Matches ansible-playbook, verified against ansible-core 2.19.4:
    # under gathering=smart, a `meta: clear_facts` in play 2 causes play 3
    # to re-run Gathering Facts.
    # Produces no per-host output line and does not count toward the
    # recap, matching ansible-core 2.19.4: its `TASK [clear]` banner
    # prints with no `ok:` beneath it, and the meta task is absent from
    # the play recap's ok= total.
    private def execute_include_role(task : Task, host : Host, deferred : Array(DeferredInclude)? = nil) : Nil
      with_runtime_include_depth_guard("role") { execute_include_role_impl(task, host, deferred) }
    end

    private def execute_include_role_impl(task : Task, host : Host, deferred : Array(DeferredInclude)? = nil) : Nil
      begin
        # loop_lenient_vars: same zero-iteration-loop reasoning as
        # execute_include_tasks's own build above (stackhpc.luks round
        # 960004) - a looped include_role:'s vars: render here with `item`
        # unbound, and Ansible never evaluates them at all when the
        # loop has zero iterations. See build_vars_context's
        # loop_lenient_vars comment.
        base_vars_context = build_vars_context(task, host, loop_lenient_vars: task_has_loop?(task))
      rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
        # Same degrade-to-one-clean-failed-task shape as the include_
        # tasks paths' own build_vars_context rescues: the include_role:
        # statement's own `vars:` block used an unknown filter,
        # Ansible fails just that include task with "No filter named
        # 'X'." instead of the whole process crashing out of execute_
        # task's include_role dispatch.
        swallow_when_error(task, host, WhenEvaluationError.new(ex.message || "Failed to render task vars"), pre_keyword: false)
        return
      end
      # Same scalar-template loop gap as execute_include_tasks above.
      #
      # resolve_loop_items_or_raise: round174 matrix scenario 12b - same
      # class of gap/fix as execute_include_tasks just above (Ansible never enters the role at all on an undefined loop:
      # source).
      begin
        # Loop-source resolution sees the alias-free snapshot (Ansible's own scoping - see #synthesize_legacy_ssh_aliases).
        loop_vars_context = loop_source_vars_context(task, host, base_vars_context)
        loop_items = resolve_loop_items_or_raise(task, host, loop_vars_context) do
          task.loop_items || resolve_loop_dict_terms(task) ||
            resolve_first_found(task, host, loop_vars_context) ||
            resolve_fileglob(task, host, loop_vars_context) ||
            resolve_with_file(task, host, loop_vars_context) ||
            resolve_loop_template(task, loop_vars_context) ||
            resolve_loop_nested(task, loop_vars_context, host.name) ||
            resolve_loop_together(task, loop_vars_context, host.name) ||
            resolve_loop_flattened(task, loop_vars_context, host.name) ||
            resolve_loop_subelements(task, loop_vars_context) ||
            resolve_loop_filetree(task, host, loop_vars_context) ||
            resolve_loop_lookup(task, loop_vars_context)
        end
      rescue ex : WhenEvaluationError
        swallow_when_error(task, host, ex)
        return
      end

      if loop_items
        # Ansible (live-verified vs 2.19.11/2.21.6, issue #604): a loop that
        # resolves to zero items prints one `skipping: [host]` line and
        # counts skipped=1 in the recap, because the `when:` never gets a
        # chance to say anything per-item; at -v that line carries the
        # module-keyed empty-loop dump.
        # Running the each below instead would print nothing at all and
        # undercount skipped, so bail out the same way execute_include_tasks
        # does for its own empty-loop case.
        if loop_items.empty?
          puts Krikri::Oneline.skip_line(host.name,
            Krikri::ResultDisplay.skip_line_suffix_empty_loop(
              no_log: skipped_no_log?(task, base_vars_context))).colorize(:cyan)
          @results[host.name]["skipped"] += 1
          # An empty loop source still registers the include's aggregate -
          # real's "No items in the list" shape (issue #888).
          register_include_loop_aggregate(task, host, [] of JSON::Any, true)
          return
        end

        loop_var = task.loop_var
        index_var = task.index_var
        unsafe_items = loop_items_derive_from_unsafe_data?(task, host.name)
        if task.loop_items_needs_flatten?
          # Unsafe-derived items are already rendered data - their render
          # pass would be a second render, so it is skipped (see
          # loop_items_derive_from_unsafe_data?).
          loop_items = flatten_with_items_one_level(
            unsafe_items ? loop_items : loop_items.map { |item| deep_render_item(item, loop_vars_context, host.name, strict: false) }
          )
        end
        mark_unsafe_loop_items(loop_items) if unsafe_items
        # Per-iteration entries for the registered aggregate (issue #888).
        role_loop_entries = [] of JSON::Any
        role_loop_failed = false
        keyword_loop_failed = false
        any_iteration_ran = false
        block_vars_context : Hash(String, JSON::Any)? = nil
        # Each item's loaded task list, run only once EVERY item's role
        # has loaded and been announced - real's strategy compiles the
        # whole loop's included files before it appends any of their
        # blocks. A multi-host caller already defers through `deferred`.
        collected_tasks = deferred ? nil : [] of Array(Task)
        loop_items.each_with_index do |item, idx|
          vars_context = base_vars_context.dup
          # Same loop_var-replaces-item rule as the task loop paths
          # (executor_loops.cr) - ansible-core binds the item ONLY
          # under the custom name.
          vars_context["item"] = item unless loop_var
          vars_context[loop_var] = item if loop_var
          vars_context["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
          if index_var
            vars_context[index_var] = JSON::Any.new(idx.to_i64)
            vars_context["ansible_index_var"] = JSON::Any.new(index_var)
          end
          # Same per-iteration vars: re-render as the looped include_tasks
          # path above (issue #483): a looped include_role:'s own vars:
          # keyed on the loop item was stuck at the pre-loop render, so
          # both the role invocation and the when: saw stale values on
          # every iteration.
          task.vars.each do |key, raw_value|
            next if key == "item" || key == loop_var || key == index_var
            vars_context[key] = raw_value
          end
          begin
            render_task_vars(task, vars_context, host.name)
          rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
            # Same per-item net as the looped include_tasks path above -
            # one failed iteration, not a process crash.
            swallow_when_error(task, host, WhenEvaluationError.new(ex.message), item_label: include_item_display_label(task, item, vars_context, host, warn: false), loop_item: vars_context[loop_var || "item"]?)
            any_iteration_ran = true
            next
          end
          status = run_include_role_once(task, host, vars_context, include_item_display_label(task, item, vars_context, host, warn: false), idx, role_loop_entries, deferred, defer_when_stats: true, collected: collected_tasks)
          role_loop_failed = true if status.in?(:failed, :failed_keyword)
          keyword_loop_failed = true if status == :failed_keyword
          block_vars_context = vars_context
          any_iteration_ran = true unless status == :skipped
        end
        # Same aggregate rule as the looped include_tasks path above: skip
        # it when an iteration's when: raised (swallow_when_error's failed
        # registration stands), register otherwise. run_include_role_once
        # runs each role's body inline, so this lands after the last
        # iteration - real registers the include_role result at the include
        # task's own completion too, with the per-item entries collected
        # into the one aggregate (live-verified vs 2.19.11, issue #888).
        unless role_loop_failed
          register_include_loop_aggregate(task, host, role_loop_entries, false)
        end
        # A keyword post-validation failure is booked only now that every
        # item's failed line has printed (issue #1499).
        book_include_loop_keyword_failure(task, host, block_vars_context || base_vars_context) if keyword_loop_failed
        unless any_iteration_ran
          # Every iteration's when: was false: real's loop finisher reports
          # ONE skipped result for the whole task ("All items skipped"
          # at -v) on top of the per-item lines already printed, and the
          # recap counts the looped task once - never once per item. Same
          # shape the looped include_tasks path books above (issue #2495:
          # itnok.install_ros_ubuntu's looped include_role printed two item
          # skips and no aggregate, and recapped skipped=2 where real says 1).
          unless skipped_result_callback_dropped?(task, item_level: false, vars_context: base_vars_context)
            puts Krikri::Oneline.skip_line(host.name, Krikri::ResultDisplay.skip_line_suffix_all_skipped(no_log: skipped_no_log?(task, base_vars_context))).colorize(:cyan)
          end
          @results[host.name]["skipped"] += 1
        end
        # A failed item already halted the host while its role compiled
        # (real marks the host failed before appending ANY of the loop's
        # blocks), so none of the collected lists run then - the same
        # halt check covers a task failure inside an earlier list.
        if lists = collected_tasks
          lists.each do |tasks|
            break if @halted_hosts.includes?(host.name)
            run_task_list(tasks, host)
          end
        end
      else
        run_include_role_once(task, host, base_vars_context, nil, deferred: deferred)
      end
    end

    # The multi-host include_role:/import_role: counterpart (issues #1240,
    # #1389). Ansible's linear strategy loads the role once per host group
    # and then runs its task list in lockstep - `included: r for host1,
    # host2`, then "role task one" on both hosts, then "role task two" on
    # both - where krikri used to run the whole role on host1 before
    # starting host2. A static import_role: has no `included:` line of its
    # own (Ansible resolves it at parse time, so nothing is announced), but
    # its role tasks are spliced into the play and reach the hosts in that
    # same lockstep.
    private def execute_include_role_multi(task : Task, hosts : Array(Host)) : Nil
      with_runtime_include_depth_guard("role") { execute_include_role_multi_impl(task, hosts) }
    end

    private def execute_include_role_multi_impl(task : Task, hosts : Array(Host)) : Nil
      deferred = [] of DeferredInclude
      hosts.each { |host| execute_include_role(task, host, deferred) }
      flush_deferred_includes(deferred, print_included: !task.is_static_import?, interleave_groups: task.is_static_import?)
    end

    private def run_include_role_once(task : Task, host : Host, vars_context : Hash(String, JSON::Any), item_label : String?, loop_index : Int32? = nil, loop_entries : Array(JSON::Any)? = nil, deferred : Array(DeferredInclude)? = nil, defer_when_stats : Bool = false, collected : Array(Array(Task))? = nil) : Symbol
      # A static import_role: (Task#is_static_import) is resolved at
      # parse time in Ansible - the import line itself produces NO
      # task result at all, ever (see the "ok" comment below), and a
      # `when:` on the import is combined onto EVERY task the role
      # expands to, not evaluated once against the import as a whole.
      # So a `when: false` import_role: must still load and expand the
      # role's tasks - each shows its own "TASK [...]"/"skipping:"
      # banner under its own real name - rather than being treated as
      # one atomic no-op with nothing printed at all. Found via
      # brunobenchimol.certbot_dns (round855): Ansible's recap
      # showed every one of geerlingguy.certbot's own tasks individually
      # skipped (`TASK [geerlingguy.certbot : Symlink certbot into
      # place.]` / `skipping:`, etc.) where this engine printed nothing
      # for that import at all, undercounting `skipped` by the role's
      # entire task count.
      #
      # A DYNAMIC include_role: (not static) keeps the old behavior
      # unchanged - Ansible's own IncludeRole task DOES produce a
      # single result of its own when its `when:` is false, so returning
      # early with one "skipping:" line for the include_role: task
      # itself is correct there (see the "ok" comment below for the
      # sibling true-branch rationale).
      if task.when_condition && !task.is_static_import?
        begin
          when_result = evaluate_include_when_items(task, vars_context, host)
        rescue ex : WhenEvaluationError
          swallow_when_error(task, host, ex, item_label: item_label)
          return :failed
        end

        unless when_result
          connection_host = host.name
          # Same export crash as the include_tasks: sibling above - this
          # include_role: line drops with it when the skip cannot be
          # exported (issue #2378's rule, second call site).
          displayed = !((Krikri::Oneline.enabled? && item_label) ||
                        skipped_result_callback_dropped?(task, item_level: !item_label.nil?, vars_context: vars_context))
          # The item's skip result is what the callback prints, so its
          # label failure warns here as it does on the include_tasks path.
          warn_include_item_label_failure(task, vars_context, host) if displayed
          shown = skipped_include_item_label(task, item_label, vars_context, !loop_index.nil?)
          suffix = shown ? " => (item=#{shown}) " : ""
          if displayed
            # The include_role: sibling of the include_tasks: line above -
            # real dumps its skip module-keyed too (issue #2894).
            item = vars_context[task.loop_var || "item"]?
            puts Krikri::Oneline.skip_line(connection_host,
              "#{suffix}#{skipped_line_suffix_for(task, host, task.when_condition, item, task.index_var, loop_index, no_log: skipped_no_log?(task, vars_context))}").colorize(:cyan)
          end
          # defer_when_stats (the looped caller): a per-item skip must not
          # bump the recap - real recaps a looped task ONCE, as skipped only
          # when EVERY iteration skipped (see the caller's aggregate).
          @results[host.name]["skipped"] += 1 unless defer_when_stats
          # The skip registers too (issue #888): a looped caller collects
          # the entry for its aggregate instead of registering here.
          if entries = loop_entries
            if item = vars_context[task.loop_var || "item"]?
              entries << include_loop_skip_entry(task, item, loop_index || 0)
            end
          else
            register_skip_result(task, host)
          end
          return :skipped
        end
      end

      # The include_role: task itself counts as one `ok` in the recap,
      # matching Ansible (verified against ansible-core 2.19.4's
      # own strategy/__init__.py: an IncludeRole result still hits the
      # same `self._tqm._stats.increment('ok', ...)` as a plain task) -
      # same fix already applied to execute_include_tasks's
      # run_include_tasks_once (see its own comment) but never mirrored
      # here. Placed after the when: check, like that one, so a
      # when:-gated include_role: that skips isn't double-counted as
      # both `ok` and `skipped`. Found benchmarking andrewrothstein.
      # terraform (round 154 v3): Ansible's cold-run recap was
      # `ok=12`, crystal's was `ok=10` - both `include_role:` calls in
      # the role (andrewrothstein.hashi, andrewrothstein.unarchivedeps)
      # were silently undercounted despite running correctly.
      #
      # NOT applied for a static import_role: (Task#is_static_import) -
      # Ansible's own IncludeRole result/stats increment only fires
      # for the genuinely dynamic include_role:; import_role: is resolved
      # at parse time and produces no task result of its own at all (see
      # is_static_import's own comment - found via round171's
      # robertdebock.revealmd).
      #
      # Incremented AFTER the role actually loads (see the `rescue` below),
      # not here - counting it eagerly double-counted a role that fails to
      # load at all (nonexistent role name): both this "ok" AND
      # fail_include's own "failed" fired for the same task. Found round185
      # benchmarking andrewrothstein.libvirt (a broken meta dependency on
      # the since-removed andrewrothstein.qemu): Ansible's recap was
      # `ok=0 failed=1` (a fatal, unrescued include_role halts the play for
      # that host immediately, same as any other fatal task), crystal's was
      # `ok=1 failed=1`.

      # Real post-validates a DYNAMIC include_role:'s ordinary task
      # keywords (run_once:/check_mode:/diff:/any_errors_fatal:) before it
      # loads the role - the IncludeRole task is a real Task there - so an
      # unconvertible play-inherited `run_once:` fails the include
      # statement itself. Only a STATIC import_role: skips that
      # (post_validate_attribute's `isinstance(self, IncludeRole) and
      # self.statically_loaded` exemption; its children get the value
      # instead - see apply_inherited_bool_keywords). Live-verified vs
      # 2.21.6, issue #1467.
      unless task.is_static_import?
        if result = include_keyword_failure(task, host, vars_context)
          replay_include_statement_readings(host)
          if item_label
            # A LOOPED include is ONE task in real's recap: every item
            # still prints its own `failed: [host] (item=X) => {...}` line
            # (keyword post-validation runs per iteration, so a two-item
            # loop prints two), but the loop books failed=1 (or ok+ignored
            # for ignore_errors:) once, after the last item, with a single
            # trailing `...ignoring` - the caller does that part.
            finish_single_task(task, host, result, vars_context: vars_context,
              item_label: item_label, loop_item: vars_context[task.loop_var || "item"]?,
              loop_var_name: task.loop_var, defer_stats: true)
            return :failed_keyword
          end
          finish_single_task(task, host, result, vars_context: vars_context)
          return :failed
        end
      end

      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)

      # Args finalization precedes every other include_role: step below
      # (role resolution, `public:`-style attribute conversion): real
      # post-validates the task's args before any of them runs, so an
      # undefined arg fails the include here, whatever else is also
      # wrong with it (live-verified vs 2.21.6, issue #2233).
      unless task.is_static_import?
        if failure = include_role_args_finalization_failure(task, substitutor)
          result = finalization_failure_json(failure, task)
          if text = finalization_error_block_text(task, failure, host, vars_context)
            TaskExecutor.stash_finalization_error_block(result, text)
          end
          replay_include_statement_readings(host)
          if item_label
            finish_single_task(task, host, result, vars_context: vars_context,
              item_label: item_label, loop_item: vars_context[task.loop_var || "item"]?,
              loop_var_name: task.loop_var, defer_stats: true)
            return :failed
          end
          finish_single_task(task, host, result, vars_context: vars_context)
          return :failed
        end
      end

      # Real converts this include_role:'s own boolean keywords (public,
      # allow_duplicates, rolespec_validate, rescuable) BEFORE it resolves the role,
      # so an unconvertible value fails the task with the conversion
      # error even when the role name would not have resolved either
      # (live-verified vs 2.19.11). Placed after the when: check above,
      # like every other task-body failure.
      if (bool_failure = task.include_role_bool_failure)
        fail_include_role_bool_keyword(task, host, bool_failure, item_label)
        return :ok
      end

      # A non-string name/role: value (present but not a string - real's
      # IncludeRole.load accepts it) dies inside the role resolution
      # itself, before the name would even be substituted. Checked here,
      # after the when: verdict and the boolean keywords, exactly like
      # real's order (see fail_include_role_invalid_definition).
      if raw_name = task.include_role_nonstring_name
        fail_include_role_invalid_definition(task, host, raw_name)
        return :ok
      end

      role_name = substitutor.substitute(task.include_role_name.as(String))

      # A templated tasks_from: renders against the import's runtime vars
      # exactly like the role name above (real resolves it before loading;
      # passed through raw, the loader hunted for a tasks file literally
      # named `{{ ... }}`, found none, and the whole role loaded as zero
      # tasks - the import's registered result then never existed for
      # later when: checks). Same render the task-listing path applies
      # (task_lister.cr); a value that does not render stays as written.
      # Real templates the whole from_files dict, so vars_from:,
      # defaults_from: and handlers_from: render the same way.
      runtime_tasks_from = render_role_from_name(task.include_role_tasks_from, substitutor)
      runtime_vars_from = render_role_from_name(task.include_role_vars_from, substitutor)
      runtime_defaults_from = render_role_from_name(task.include_role_defaults_from, substitutor)
      runtime_handlers_from = render_role_from_name(task.include_role_handlers_from, substitutor)

      inherited = include_inherited_play(task)
      # The play's `collections:` reach the role's not-found search-path
      # display (live-verified vs 2.19.11: the prefix shows for an
      # include_role: in a play that sets collections:).
      inherited.collections = task.include_role_collections || [] of String

      # ansible_parent_role_names: the ancestor role-name chain leading to
      # THIS include_role: call - if this include_role task itself
      # belongs to another role's tasks (task.role_name set), the loaded
      # role's own parent chain is that enclosing role's own parent
      # chain plus the enclosing role's own name.
      child_parent_names = (task.role_parent_names || [] of String) + (task.role_name ? [task.role_name.as(String)] : [] of String)
      child_parent_paths = (task.role_parent_paths || [] of String) + (task.role_path ? [task.role_path.as(String)] : [] of String)
      # task.role_defaults already represents the FULL accumulated
      # ancestor-chain default set (RoleLoader#load_role merges
      # parent_defaults into it before assigning), not just this role's
      # own defaults/main.yml - so simply forwarding it here propagates
      # the whole chain, same accumulate-not-replace approach as
      # child_parent_names/child_parent_paths above. See RoleLoader#
      # load_role's own comment on why this needs to happen at all.
      child_parent_defaults = task.role_defaults || Hash(String, JSON::Any).new

      rendered_include_vars = render_include_role_vars(task.include_role_vars, vars_context, host.name)
      # The invocation vars' ORIGINS: the include/import task's own
      # `vars:` entries, source-mapped at stamp_task_source time - real
      # points a name-template error inside one at the PLAYBOOK's
      # vars: entry (live-verified vs 2.19.11: both import_role: and
      # include_role: `vars: {irq: "{{ undef_irq }}"}` report
      # site.yml:<vars line>:<value column>).
      include_role_var_origins = if (irv = task.include_role_vars) && !irv.empty?
                                   o = Hash(String, VarOrigin).new
                                   task.vars_origins.each { |key, origin| o[key] = origin if irv.has_key?(key) }
                                   o
                                 else
                                   Hash(String, VarOrigin).new
                                 end

      # Converted public:/allow_duplicates: (templated spellings
      # render against this host's vars first, then convert through
      # real's bool table - an unconvertible rendered value is the
      # same task failure as the literal one).
      resolved_public = task.include_role_public
      if (pub_tmpl = task.include_role_public_tmpl)
        native_pub = VariableSubstitutor::Rerender.whole_span_structured(vars_context, pub_tmpl)
        resolved_public = native_pub ? RoleBoolKeywords.convert_rendered(native_pub) : RoleBoolKeywords.convert_rendered(JSON::Any.new(substitutor.substitute(pub_tmpl)))
      end
      resolved_allow_dup = task.include_role_allow_duplicates
      if (ad_tmpl = task.include_role_allow_duplicates_tmpl)
        native_ad = VariableSubstitutor::Rerender.whole_span_structured(vars_context, ad_tmpl)
        resolved_allow_dup = native_ad ? RoleBoolKeywords.convert_rendered(native_ad) : RoleBoolKeywords.convert_rendered(JSON::Any.new(substitutor.substitute(ad_tmpl)))
      end
      # A dict-form name's params render per invocation too, and sit
      # UNDER the statement's vars: (real's get_vars order) but OVER
      # the role's own vars/main.yml.
      effective_include_vars = rendered_include_vars
      if (bvars = task.static_import_block_vars) && !bvars.empty?
        rendered_bvars = render_include_role_vars(bvars, vars_context, host.name)
        effective_include_vars = rendered_bvars.merge(rendered_include_vars)
      end
      if (dict_params = task.dict_role_params) && !dict_params.empty?
        rendered_dict = render_include_role_vars(dict_params, vars_context, host.name)
        effective_include_vars = rendered_dict.merge(rendered_include_vars)
      end

      begin
        included_tasks, included_handlers = RoleLoader.load_single_role(
          role_name,
          effective_include_vars,
          # Only a STATIC import_role: pushes its own tags down onto the
          # loaded tasks (Ansible's static-inheritance rule, same as a
          # roles: entry); an include_role:'s declared tags stay with the
          # statement - live-verified vs 2.19.11: `include_role:
          # {name: r}, tags: [debug]` under `--tags debug` does NOT run
          # r's untagged tasks, while the same directive on import_role:
          # does.
          task.is_static_import? ? task.tags : [] of String,
          inherited,
          task.include_role_dir.as(String),
          runtime_tasks_from,
          child_parent_names,
          child_parent_paths,
          child_parent_defaults,
          # The ancestor chain's defaults origins travel with the values
          # (see Task#role_default_origins).
          task.role_default_origins,
          include_role_var_origins,
          runtime_vars_from,
          runtime_defaults_from,
          runtime_handlers_from,
          public: resolved_public,
          allow_duplicates: resolved_allow_dup,
          dedup_via_play: task.is_static_import?
        )
      rescue ex : RemovedModuleError
        # A tombstone-removed module inside the role's own tasks is the
        # include_role task's own fatal failure in Ansible, like the
        # role-not-found case below - not the whole-run load refusal.
        fail_include_role_removed_module(task, host, ex)
        return :ok
      rescue ex : RemovedActionError
        # A removed bare `include:` inside the role's own tasks is the
        # include_role task's own fatal failure too, in the same shape the
        # include_tasks path above prints (live-verified vs 2.21.6).
        fail_include_removed_module(task, [host], ex)
        return :ok
      rescue ex : RoleFromFileMissingError
        # A defaults_from:/vars_from:/tasks_from:/handlers_from: name
        # that resolves to no file in the role aborts the role compile
        # the same way a missing role does (issue #2566). :failed tells a
        # looped caller not to run the role lists it already collected -
        # real marks the host failed while compiling the loop's included
        # files, so none of them run.
        fail_include_role_from_file_missing(task, host, ex.message || "Could not find specified file in role")
        return :failed
      rescue ex : RoleNotFoundError
        # include_role: naming a role that resolves nowhere is
        # Ansible's own fatal include failure shape (live-verified vs
        # 2.21.6): the loader's AnsibleError is the task result's own
        # exception, so the callback prints the "[ERROR]: The role 'x'
        # was not found in: <search paths>" block on STDOUT with the
        # role-name VALUE's own Origin, the task result is the
        # two-key fatal dump `{"changed": false, "msg": ...}`, and
        # the play HALTS for that host unconditionally - ignore_errors:
        # does NOT apply (live-verified: `failed=1 ignored=0`, the next
        # task never runs, rc=2), unlike every ordinary module failure.
        # A TEMPLATED name adds real's value lineage on top: the templated
        # result keeps its source value's origin tag, so a name resolved
        # through a variable-access chain points the Origin at the
        # defining file's value position (issue #810) - the looped case
        # keeps its own per-item Origin rule.
        lineage_origin = if loop_index.nil? && (raw_name = task.include_role_name) && raw_name.includes?("{{")
                           templated_value_lineage_origin(task, host, raw_name, role_name, vars_context, substitutor)
                         end
        fail_include_role_not_found(task, host, ex.message || "role not found", loop_index, lineage_origin, ex.render)
        return :ok
      rescue ex
        # A whole-run parser refusal from the role's own tasks (a bad
        # `vars:`/`loop_control:`, a conflicting action statement, invalid
        # YAML) is real's rc=4 abort even when include_role: reaches the
        # role at run time - see WholeRunLoadRefusal.rethrow; the
        # play-loop rescue in krikri-playbook.cr prints the [ERROR] render.
        WholeRunLoadRefusal.rethrow(ex)
        fail_include(task, host, "Failed to load role '#{role_name}': #{ex.message}")
        return :ok
      end

      # The role loaded, so this statement's "included:" display never
      # shows what its own `when:` captured - real drops the readings with
      # that result (see hold_include_statement_readings).
      drop_include_statement_readings(host)
      # A dynamic include_role: with public: true publishes into the
      # play-wide layers from here on (the loader wrote the synthesized
      # play's dyn fields; copy them into this executor's layers).
      if resolved_public == true && !task.is_static_import?
        inherited.dyn_public_defaults.each { |k, v| @dyn_public_defaults[k] = v }
        inherited.dyn_public_vars.each { |k, v| @dyn_public_vars[k] = v }
        inherited.dyn_public_default_origins.each { |k, v| @dyn_public_default_origins[k] = v }
        inherited.dyn_public_var_origins.each { |k, v| @dyn_public_var_origins[k] = v }
      end
      apply_include_attrs(task, included_tasks)

      # The import statement's own ignore_errors: rides real's static
      # keyword inheritance onto every loaded task (live-verified vs
      # 2.19.11, issue #1121: a failing role task under an
      # `import_role: ... ignore_errors: true` prints "...ignoring" and
      # books ok+=1/ignored+=1, not a fatal). Only for a STATIC import -
      # a dynamic include_role:'s keywords do not reach its children -
      # and only when the statement itself wrote ignore_errors:, so a
      # play-level inherited value isn't clobbered and a child's own
      # explicit ignore_errors: wins.
      if task.is_static_import? && task.ignore_errors_explicit?
        included_tasks.each do |included_task|
          unless included_task.ignore_errors_explicit?
            included_task.ignore_errors = task.ignore_errors?
            included_task.ignore_errors_expr = task.ignore_errors_expr
          end
        end
      end

      # Same parent-when-PREPENDED propagation import_tasks: already
      # applies to its own flattened tasks (playbook_parser.cr's
      # try_parse_import_tasks - see that code's own comment on why
      # prepended, not appended, matters for short-circuit evaluation
      # order) - import_role: needed the identical fix, applied here at
      # runtime since (unlike import_tasks:, resolved fully at parse
      # time) the role's tasks aren't loaded until this include_role:
      # task actually executes.
      if task.is_static_import? && (biw = task.block_inherited_when)
        included_tasks.each do |loaded_task|
          own = loaded_task.when_condition_list || (loaded_task.when_condition ? [loaded_task.when_condition.as(String)] : [] of String)
          # Block clauses sit OUTSIDE the import's own when:/child clauses.
          loaded_task.when_condition_list = biw.conditions + own
          loaded_task.when_condition = loaded_task.when_condition ? (own.empty? ? biw.condition : "(#{biw.condition}) and (#{loaded_task.when_condition})") : biw.condition
          loaded_task.block_inherited_when = biw
        end
      end
      if task.is_static_import? && (import_when = task.when_condition)
        # Handlers are deliberately excluded: they're only ever executed
        # when notified via flush_handlers, not gated by whatever
        # skipped the import itself - propagating the import's when:
        # onto a handler DEFINITION would be a behavior Ansible
        # doesn't have, not a fix for anything seen live.
        import_when_list = task.when_condition_list
        # The import line's own when: token positions (recorded at parse
        # time, see parse_include_role) travel to every loaded task so a
        # failing inherited clause still prints real's [ERROR] chain with
        # its "caused by" Origin in the importing file (issue #1231) - the
        # role's own file has no such clause to locate.
        import_when_origins = task.imported_when_origins
        inherited_origin = import_when_origins.try { |origins| origins[import_when]? }
        included_tasks.each do |included_task|
          if import_when_origins
            child_origins = included_task.imported_when_origins ||= Hash(String, {String, Int32, Int32}).new
            import_when_origins.each { |text, origin| child_origins[text] = origin }
          end
          if inherited_origin && included_task.when_condition.nil? &&
             included_task.when_condition_list.nil? && included_task.inherited_when_origin.nil?
            included_task.inherited_when_origin = inherited_origin
          end
          included_task.when_condition = included_task.when_condition ? "(#{import_when}) and (#{included_task.when_condition})" : import_when
          # Same always-list rule as the parser's import_tasks: path
          # (round 5210000, clouddrove.ansible_role_common): import-when
          # and child-when are separate strict conditionals in real, so
          # the scalar+scalar case must not ride the joined string.
          parent_items = import_when_list || [import_when]
          own_items = included_task.when_condition_list || (included_task.when_condition ? [included_task.when_condition.as(String)] : [] of String)
          included_task.when_condition_list = parent_items + own_items
          included_task.add_non_string_when_clauses(task.non_string_when_clauses)
          PlaybookParser.record_parent_chain_when([included_task], parent_items, import_when_origins)
        end
      end

      # The detached statement's identity anchors the run-time dependency
      # dedup (issue #320): a STATIC import_role: inside a tagged
      # dependency's task stream owns that invocation's results - real
      # splices the imported role's tasks INTO it (the import produces no
      # result of its own), so the imported body's own tasks are what
      # mark the tally, and without carrying the tag they would leave a
      # later identical occurrence with an untallied identity (running
      # again, where real silently skips).
      if task.is_static_import? && (import_key = task.role_dedup_key) && (import_occurrence = task.role_occurrence_id)
        included_tasks.each do |included_task|
          included_task.role_dedup_key = import_key
          included_task.role_occurrence_id = import_occurrence
        end
      end

      @results[host.name]["ok"] += 1 unless task.is_static_import?

      # Real v2_playbook_on_include line for a dynamic include_role.
      deferred_label : String? = nil
      unless task.is_static_import?
        connection_name = host.name
        # Same label rule as the include_tasks: lines above, because real
        # renders both through the one v2_playbook_on_include callback:
        # a no_log include_role's IncludedFile special vars carry
        # _ansible_no_log even without a loop item, so its included: line
        # prints ` => (item=(censored due to no_log))` where krikri used
        # to drop the suffix entirely (issue #2923).
        shown_label = included_line_item_label(task, item_label, included_line_label_value(task, item_label, vars_context), vars_context)
        deferred_label = shown_label
        unless deferred
          suffix = shown_label ? " => (item=#{shown_label})" : ""
          # The included: line carries _role_name verbatim - a dict-form
          # name prints its mapping repr, not the resolved role.
          included_label = task.dict_role_params ? task.name.sub(/^[^ ]+ : /, "") : role_name
          puts "included: #{included_label} for #{connection_name}#{suffix}".colorize(:cyan)
        end
        # The successful include registers its result here (issue #888) - a
        # looped caller collects the entry for its aggregate instead.
        if entries = loop_entries
          if item = vars_context[task.loop_var || "item"]?
            entries << include_loop_success_entry(task, item, loop_index || 0)
          end
        else
          register_include_result(task, host)
        end
      end
      # A successful dynamic include statement itself books an `ok` (line
      # above) - real's include task result is a real non-skipped result,
      # so it counts as "ran" for the tally. The static import produces no
      # result of its own, so only its loaded tasks (tagged above) decide
      # the tally, per task like real.
      mark_role_dep_ran(task, host) unless task.is_static_import?

      # Round 26 originally had an eager re-render of each loaded task's
      # `name:` here (against just the include_role: `vars:` passed in) to
      # fix a role's tasks/main.yml `name: "Create group {{ _child_group
      # }}"` staying literal in the "TASK [...]" banner - found via
      # prometheus.prometheus.alertmanager's own `_common` role include
      # (`_common_system_group: "{{ alertmanager_system_group }}"` passed
      # as include_role vars:). That eager pass is now not just redundant
      # but actively harmful: `render_task_name_for_display` (0.9.353)
      # already re-renders every task name lazily, right before print,
      # against the task's own FULL vars_context (role defaults/vars +
      # magic vars + include_role vars - everything, not just what this
      # one include_role: call happened to pass). This eager pass's own
      # context was always a strict subset of that (missing the newly-
      # loaded role's own vars/main.yml entries and its
      # ansible_parent_role_names/ansible_collection_name magic vars,
      # neither available until the task actually executes) - fine for a
      # name referencing ONLY an explicitly-passed include_role var (round
      # 26's case), but for a name referencing anything else (round 28's
      # `_common_service_name`, computed internally by _common's own
      # vars/main.yml from `ansible_parent_role_names`/
      # `ansible_collection_name` - never passed as an include_role var at
      # all) the substitution failed to "undefined" and PERMANENTLY BAKED
      # THAT WRONG VALUE into `t.name`, since `render_task_name_for_display`
      # only re-renders a name that still contains `{{` - "undefined" has
      # none, so the later, correct, full-context render never got a
      # chance to run. Found live via prometheus.prometheus.pushgateway's
      # own "Create systemd service unit {{ _common_service_name }}" task
      # (round 28) - reproduced by inserting a probe task right before it:
      # the probe's own BODY correctly resolved `_common_service_name` to
      # "pushgateway" via the exact same vars_context machinery, proving
      # the value was never actually unavailable - only this eager,
      # narrower pre-render had gotten there first and gotten it wrong.

      # One fresh invocation identity per run_include_role_once call -
      # per host, per loop item - what meta: end_role keys its per-host
      # flag on (see Task#role_invocation_id).
      invocation_id = Random::Secure.hex(8)
      (included_tasks + included_handlers).each do |included_task|
        included_task.role_invocation_id = invocation_id
      end

      # Same loop binding an include_tasks: statement's file gets: the
      # custom name (or "item") and index_var reach the loaded role's
      # tasks AND its handlers.
      propagate_include_loop_binding(task, vars_context, included_tasks)
      propagate_include_loop_binding(task, vars_context, included_handlers)

      # flatten_handler_blocks: a dynamically include_role:'d role can
      # equally define a block:-wrapped handler in its own
      # handlers/main.yml - same expansion the play's own static
      # handlers get in #initialize, needed here too since this is the
      # other (and only other) place a block-type Task can enter
      # @handler_runner's flat handler list.
      unless included_handlers.empty?
        # One handler block for this include, loaded after everything
        # static - ansible appends a dynamic role's handler blocks to the
        # play's list, and its reversed-block search then prefers them
        # over every earlier block (see Task#handler_block_id). Set
        # before flattening so a block:-wrapped handler's children
        # inherit it.
        block_id = (@handler_runner.handlers.max_of?(&.handler_block_id) || 0) + 1
        included_handlers.each { |handler| handler.handler_block_id = block_id }
        @handler_runner.handlers.concat(flatten_handler_blocks(included_handlers))
      end

      # Tag selection over the run-time-loaded tasks - see
      # #filter_runtime_loaded. For a static import_role: the statement's
      # own tags already travelled with the loaded tasks (RoleLoader
      # merges them, exactly like a roles: entry's); for a dynamic
      # include_role: they deliberately did not - real Ansible gives the
      # children only the parent-chain context.
      included_tasks = filter_runtime_loaded(included_tasks, task)

      if collector = deferred
        # A role's rendered invocation vars, from-files and loop binding
        # are baked into the loaded tasks, so hosts may only share one
        # list when those agree too - the same identity Ansible's
        # IncludedFile equality compares before it hands two hosts the
        # same blocks.
        item_discriminator = vars_context[task.loop_var || "item"]?.try(&.to_json) || ""
        discriminator = "#{rendered_include_vars.to_a.sort_by(&.[0]).to_json}\u0000#{runtime_tasks_from}\u0000#{task.include_role_dir}\u0000#{item_discriminator}"
        collector << DeferredInclude.new(host, task.dict_role_params ? task.name.sub(/^[^ ]+ : /, "") : role_name, deferred_label, discriminator, included_tasks)
        return :ok
      end

      if collector = collected
        # A LOOPED include_role: loads every item's role (and announces
        # it) before the first role's first task runs: real's strategy
        # compiles all the loop's included files first and only then
        # appends their blocks (issue #2566).
        collector << included_tasks
        return :ok
      end

      run_task_list(included_tasks, host)
      :ok
    end

    # Recursively renders every string field of a loop item that is
    # itself a template (Hash/Array values are walked; a String
    # containing "{{" is substituted through *vars_context*, everything
    # else is returned unchanged) - see execute_include_tasks for why
    # this matters for bare (non-`{{ }}`) when: conditions.
    private def resolve_role_relative_src(task : Task, params : Hash(String, String)) : Hash(String, String)
      src = params["src"]?
      # A None src (`src:` with no value - the parser wires literal nulls
      # as NONE_SENTINEL, same as a whole-span null template) behaves like
      # the empty string always did here - the module's own required-
      # argument check fails the task downstream.
      src = "" if src == Krikri::NONE_SENTINEL
      return params if src.nil? || src.starts_with?('/')

      # The remote-path guard matters ONLY for synchronize - pull mode's
      # src: (and an explicit user@host:path anywhere) is an rsync remote
      # spec, not a controller-relative path - but a ':' in a copy:/
      # template: src is meaningless anyway, so the guard is
      # unconditional.
      return params if src.includes?(':') || src.starts_with?("rsync://")

      # synchronize resolves a relative src: through a chain of its own
      # (the ansible.posix action plugin's _get_absolute_path) and,
      # unlike copy:/template:/assemble:, always hands its module an
      # ABSOLUTE path - even when nothing on that chain exists. See
      # synchronize_absolute_src.
      if task.module_name == "ansible.posix.synchronize"
        return rewrite_src_absolute(params, src, synchronize_absolute_src(task, src))
      end

      subdir = case task.module_name
               when "ansible.builtin.copy"     then "files"
               when "ansible.builtin.template" then "templates"
               when "ansible.builtin.assemble" then "files"
               end
      return params unless subdir

      role_dir = case task.module_name
                 when "ansible.builtin.copy" then task.role_files_dir
                 when "ansible.builtin.template"
                   # No templates/ dir at all: Ansible's own search
                   # list for a relative template: src: goes from
                   # <role>/templates/<src> straight to <role>/<src> (the
                   # ROLE ROOT - verified against ansible-core 2.19's
                   # "Searched in:" list; it does NOT search role files/).
                   # A role that keeps everything under files/templates/
                   # (alivx.ansible_cis_nginx_hardening's
                   # src: "files/templates/nodejs.conf") resolves via that
                   # role-root candidate, so without this the
                   # role_templates_dir-nil guard below returned params
                   # unresolved and the task failed with "Template file
                   # not found on controller" where ansible-playbook
                   # changed the file.
                   task.role_templates_dir || task.role_path
                 when "ansible.builtin.assemble" then task.role_files_dir
                 end
      return params unless role_dir

      candidate = role_chain_src_candidate(task, src, subdir, role_dir)
      # A TOTAL miss (nothing under the role chain, task dir, or role
      # root exists): copy:'s and template:'s controller-side lookup
      # (_find_needle) RAISES there - AnsibleFileNotFound with the full
      # "Searched in:" list naming the still-RELATIVE src - so handing
      # either module an absolute-but-nonexistent path (the rewrite
      # below) turns the error into the listless absolute-src wording
      # real never produces. Leave the src untouched for those two and
      # let the downstream controller lookup fail with real's exact
      # text; assemble: keeps the role-dir-joined fallback it has always
      # had.
      unless candidate
        return params if {"ansible.builtin.copy", "ansible.builtin.template"}.includes?(task.module_name)
        candidate = File.join(role_dir, src)
      end

      rewrite_src_absolute(params, src, candidate)
    end

    # The src: value a resolution chain hands its module. Both callers'
    # candidates are already absolute - which they must be:
    # #inline_copy_source_content's own "is this a real controller-side
    # path that needs staging to a remote host" gate is
    # `src.starts_with?('/')` - a relative candidate (which this always
    # was whenever krikri-playbook is invoked with a relative playbook
    # path, the common case) silently skipped that gate entirely,
    # leaving `src:` as an unresolved relative string in the params sent
    # to copy.cr's plugin binary - which runs ON THE REMOTE HOST, where
    # that relative path never existed. Found via robertdebock.dns's
    # "Place override.conf" (a role-relative copy: src: reached over a
    # real SSH connection, previously untested - every prior
    # copy:-with-role-relative-src: round used either remote_src: true
    # or a local connection).
    private def rewrite_src_absolute(params : Hash(String, String), src : String, path : String) : Hash(String, String)
      # Real's loader normalizes every path it resolves (unfrackpath ->
      # os.path.normpath), which strips the trailing separator - an EMPTY
      # relative src (`{{ var }}` rendering to "", apolloclark.mysql_deploy's
      # default `mysql_db_file`) dwims to the role's templates/ dir (or the
      # role root when there is none) and then fails the read with
      # "Is a directory: '<dir>'" naming the path WITHOUT a slash. Crystal's
      # File.expand_path keeps the separator, so the slash survived into the
      # loader's error text. Never strip past the filesystem root itself.
      expanded = File.expand_path(path)
      # A trailing "/" on a copy: src: is Ansible's directory-copy SIGNAL
      # (rsync's convention: contents land directly in dest) - real's dwim
      # keeps it because os.path.join preserves the user's trailing
      # separator, and copy's _copy_directory reads it to pick the dest
      # layout. Stripping it here (as the unfrackpath normalization above
      # does) made stage_directory_copy_source stage the tree under a
      # slash-less scratch path, so the copy module then copied the whole
      # tree into dest/<scratch-basename> - a FRESH random-named subdir on
      # EVERY run: bertvv.mailserver's "Copy SSL key to directory" reported
      # changed on the warm run where ansible-playbook reported ok, and
      # dest accumulated a new hidden .krikri-* subdir per run (issue #739).
      # Re-append the user's own trailing separator so the signal survives
      # into the src the plugin (and its directory-copy dispatch) sees.
      expanded = expanded == "/" ? expanded : expanded.rstrip('/')
      resolved = params.dup
      resolved["src"] = src.ends_with?('/') && !expanded.ends_with?('/') ? expanded + "/" : expanded
      resolved
    end

    # The role-relative src: candidates real finds, in its own order: the
    # role's own files:/templates: dir, then the ROLE ROOT, then the
    # parent-role chain. Ansible searches a role task's ENTIRE
    # parent-role chain, not just the currently-executing role's own dir -
    # a shared/generic role commonly relies on this to let each CALLING
    # role supply its own asset under the same relative name
    # (prometheus.prometheus's own `_common` role, invoked by every
    # exporter role: `src: "{{ _common_service_name }}.service.j2"`
    # resolves to `node_exporter/templates/node_exporter.service.j2` when
    # invoked FROM node_exporter, not to any file inside _common's own
    # templates/ dir at all). Checked nearest-parent-first
    # (role_parent_paths is root-first, so reversed here).
    private def role_chain_src_candidate(task : Task, src : String, subdir : String, role_dir : String) : String?
      candidate = File.join(role_dir, src)
      return candidate if File.exists?(candidate)
      # Some roles bake the subdir prefix into src: itself (buluma.
      # confluence's own `src: "./templates/opt/atlassian/confluence/
      # bin/setenv.sh.j2"` - "templates/" already there, meant to resolve
      # against the ROLE ROOT, not role_templates_dir/role_files_dir
      # again) - the same "prefix already baked in" idiom already handled
      # for first_found's own paths: entries
      # (ExpressionEvaluator#resolve_first_found_roots). Without this,
      # File.join(role_dir, src) doubled the subdir
      # (".../templates/templates/opt/...", never existing), while
      # ansible-playbook correctly resolves it against the role root.
      # Tried only as a fallback (role_dir/src checked first, matching
      # every existing role using the plain "opt/atlassian/..." form
      # without the prefix) so neither idiom regresses the other.
      if role_root_candidate = task.role_path.try { |root| File.join(root, src) }
        return role_root_candidate if File.exists?(role_root_candidate)
      end
      if parent_paths = task.role_parent_paths
        parent_paths.reverse_each do |parent_path|
          parent_candidate = File.join(parent_path, subdir, src)
          return parent_candidate if File.exists?(parent_candidate)
        end
      end
      nil
    end

    # The path real's synchronize action plugin hands its module for a
    # relative src:, walking _get_absolute_path's own list: path_dwim_relative
    # searches <role>/files/<src> whether or not the role ships a files/
    # dir, then <role>/<src> (the ROLE ROOT), then the loader basedir's
    # files/<src>, and returns the LAST entry - path_dwim(src), i.e.
    # <playbook dir>/<src> - when nothing on the list exists. That miss is
    # what tinyblargon.docker_deploy's "Copy the deployment" hits (`src:
    # "docker-deploy/"` in a role with no files/ dir): real's failing rsync
    # `cmd` names "<playbook dir>/docker-deploy/", where leaving the src
    # relative named the bare "docker-deploy/". A playbook-level (non-role)
    # task gets the same list minus the role entries.
    private def synchronize_absolute_src(task : Task, src : String) : String
      if role_dir = task.role_files_dir
        candidate = File.join(role_dir, src)
        return candidate if File.exists?(candidate)
      end
      if role_root = task.role_path
        candidate = File.join(role_root, src)
        return candidate if File.exists?(candidate)
      end
      basedir = File.expand_path(@playbook_dir)
      files_candidate = File.join(basedir, "files", src)
      return files_candidate if File.exists?(files_candidate)
      File.join(basedir, src)
    end

    # copy.cr runs on the *target* host (uploaded there like every other
    # plugin, unlike template: - an action plugin that runs on the
    # controller and already handles this correctly by reading its own
    # src: file locally before dispatch). A copy: task's `src:` names a
    # file on the *controller*, so copy.cr's own `File.exists?(src)`
    # check - a plain local filesystem check, from the perspective of
    # wherever it's actually running - can never find it once the play
    # targets a genuinely remote host: the file was never transferred
    # there. Found via konstruktoid-hardening's "Add cracklib password
    # list" (its only `copy:` task with a real src: file, previously
    # entirely untested territory) - failed with "Source file not found"
    # citing the exact real (and really-existing-on-the-controller) path.
    #
    # Read here, on the controller, and forwarded as `content:` instead -
    # copy.cr already has a fully-working content-write path (used by
    # any `copy: {content: ..., dest: ...}` task), so this reuses it
    # rather than needing a separate upload mechanism. Left alone for
    # `remote_src: true` (Ansible's own remote-to-remote copy,
    # where src: already refers to a path on the target, not the
    # controller - reading it here would be wrong) and for a local
    # connection (copy.cr already runs on the same filesystem as the
    # controller in that case, so src: already resolves correctly as-is -
    # converting it anyway would only change check-mode's message
    # ("Would copy SRC to DEST" -> a generic content message) for no
    # actual correctness gain).
    # Above this size, embedding the file as a `content` param string
    # would make the JSON config too large to safely round-trip through
    # #execute_remote_plugin's own base64 encoding of the *whole config*
    # (see the comment on that call): a real bug found benchmarking
    # ansible-community.ansible-vault's own "Install Vault" task, which
    # `copy:`s a ~530MB downloaded Vault release binary - Crystal
    # stdlib's `Base64.encode_size` computes `str_size * 4` as native
    # Int32 arithmetic before the final `.to_i`, and a base64'd-then-
    # JSON-escaped-then-base64'd-again 530MB payload comfortably clears
    # 2^31, crashing the whole engine with an unhandled OverflowError
    # partway through a run - not a graceful per-task failure.
    INLINE_COPY_MAX_BYTES = 8 * 1024 * 1024
  end
end
