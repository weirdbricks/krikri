require "./executor"
require "../unsafe_values"
require "krikri-jinja/krikri_jinja"
require "../jinja_host_context"

module Krikri
  class TaskExecutor
    # *override_vars_context* - a prebuilt, loop-item-bound vars context
    # for a LOOPED task's per-item notification rendering (see
    # #notify_looped_items in executor_loops.cr); nil - every regular
    # call site - keeps the task-level build_vars_context, which has no
    # `item` bound and is the correct scope for a non-looped task.
    private def notify_handlers(task : Task, host : Host, notify_list : Array(String), override_vars_context : Hash(String, JSON::Any)? = nil) : Nil
      return if notify_list.empty?

      unless notify_list.any?(&.includes?("{{"))
        notify_list.each do |handler_name|
          raise_unless_handler_exists(handler_name, task, host)
          @handler_runner.notify(host, handler_name)
        end
        return
      end

      names = @rendered_notify_names.delete({task, host})
      unless names
        vars_context = override_vars_context || build_vars_context(task, host)
        substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
        names = render_notify_list(task, notify_list, vars_context, substitutor)
      end

      # Matching renders handler names of its own, which is not a read of
      # THIS notify value, so it runs outside the site registered above.
      names.each do |handler_name|
        raise_unless_handler_exists(handler_name, task, host)
        @handler_runner.notify(host, handler_name)
      end
    end

    # The handler names each executed task's templated `notify:` rendered
    # to, per host - see #render_notify_post_validate. Keyed by identity
    # (holding the Task itself, so a looped task's per-item duplicate
    # stays alive and cannot be confused with a later task) rather than by
    # a name, which a reused object id could not keep apart.
    @rendered_notify_names = Hash(Tuple(Task, Host), Array(String)).new

    # Renders *task*'s templated `notify:` list for *host* WITHOUT
    # notifying anything, keeping the names for the notifying dispatch of
    # the same execution. Real post-validates the list as part of running
    # the task (executor/task_executor.py's _execute_internal, after the
    # conditional and before the module runs), so a fact read inside it
    # prints its INJECT_FACTS_AS_VARS block even when the result turns out
    # unchanged - or failed - and the strategy never notifies at all
    # (live-verified against 2.21.6: an unchanged notifying task still
    # printed the block, issue #2127).
    private def render_notify_post_validate(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor? = nil, cache : Bool = true) : Nil
      notify_list = task.notify
      return if notify_list.nil? || notify_list.empty?
      return unless notify_list.any?(&.includes?("{{"))
      sub = substitutor || VarSubstitutor.new(vars: vars_context, host_name: host.name)
      names = render_notify_list(task, notify_list, vars_context, sub)
      # A LOOPED item never reuses this: #notify_looped_items re-renders
      # every item against its bound context, so holding each item's
      # duplicate task alive here would only grow the cache.
      @rendered_notify_names[{task, host}] = names if cache
    end

    # Renders one task's whole `notify:` list. Real post-validates the
    # WHOLE list in ONE templating operation (playbook/base.py's
    # post_validate hands the list, not its entries, to Templar#template),
    # so a top-level fact read inside it prints the INJECT_FACTS_AS_VARS
    # block once, Origin'd at the notifying scalar. Without a render site
    # the read had no placeable Origin and stayed silent (issue #2127:
    # ableton.prometheus_node_exporter's `notify: "Restart node_exporter
    # for {{ ansible_service_mgr }}"` printed nothing, while real named the
    # notify value token and its excerpt). Live-verified against 2.21.6, a
    # two-entry list included: one block, at the first entry that read a
    # fact.
    private def render_notify_list(task : Task, notify_list : Array(String), vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Array(String)
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, "notify", notify_list.join("\n"))
      begin
        notify_list.flat_map { |handler_name| render_notify_names(handler_name, vars_context, substitutor) }
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # The handler names one `notify:` entry resolves to. A
    # `notify: "{{ some_list_var }}"` whose ENTIRE value is one pure `{{ }}`
    # span can itself resolve to a real LIST of handler names, not just a
    # single name - Ansible notifies every element (and, for an EMPTY list,
    # notifies nothing at all - no error). Verified live against
    # ansible-core 2.19.12. #substitute always flattens to one STRING
    # (Crinja's own repr for an empty list is the literal text "[]"), which
    # used to be treated as a single handler literally NAMED "[]" - found
    # via ome.ice's own dependency role ome.deploy_archive, whose
    # `notify: "{{ deploy_archive_notifies }}"` (default: an empty list)
    # crashed the whole run with "The requested handler '[]' was not found"
    # instead of silently notifying nothing.
    private def render_notify_names(handler_name : String, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Array(String)
      return [handler_name] if UnsafeValues.unsafe_for?("notify", handler_name)

      stripped = handler_name.strip
      if stripped.starts_with?("{{") && stripped.ends_with?("}}")
        structural = begin
          VariableSubstitutor::JinjaRenderer.evaluate_structured(
            VarSubstitutor.whole_span_expression(stripped), vars_context, strict: true
          )
        rescue
          nil
        end
        if structural && (list = structural.as_a?)
          return list.map { |item| item.as_s? || item.to_s }
        end
      end

      rendered = handler_name.includes?("{{") ? (substitutor.substitute(handler_name) rescue handler_name) : handler_name
      [rendered]
    end

    # Batching-only, deliberately narrower than #handler_answers_to?:
    # true ONLY when this task's notify: is CERTAIN to abort the run - a
    # literal (untemplated) name that no handler's literal name or
    # listen: topic answers to, with no templated handler name/topic in
    # the play that might still turn out to match at flush time. Anything
    # uncertain answers false and keeps its batching, so the ordinary
    # case pays nothing. See TaskBatcher.plan's *aborts_on_notify*
    # comment for why the batch has to end here.
    private def certainly_aborts_on_notify?(task : Task) : Bool
      notify_list = task.notify
      return false if notify_list.nil? || notify_list.empty?

      handlers = @handler_runner.handlers
      answerable = Set(String).new
      handlers.each do |handler|
        return false if handler.name.includes?("{{")
        answerable << handler.name
        # A handler's listen: is itself single-string-or-list (Ansible; CVi.thanos round 811339) - every topic it lists is
        # answerable.
        (handler.listen || [] of String).each do |listen_topic|
          return false if listen_topic.includes?("{{")
          answerable << listen_topic
        end
      end

      notify_list.any? do |notify_name|
        next false if notify_name.includes?("{{")
        bare_name = (idx = notify_name.rindex(" : ")) ? notify_name[(idx + 3)..] : notify_name
        !answerable.includes?(notify_name) && !answerable.includes?(bare_name)
      end
    end

    # Ansible aborts the run the moment a task notifies a name no
    # handler answers to - see `HandlerNotFoundError`'s own comment for
    # why this lives here (run time, only for a notification actually
    # fired) rather than in a parse-time sweep, and for exactly what
    # ansible-core 2.19.4 does in each case.
    #
    # The "does anything answer to this name" test deliberately mirrors
    # `HandlerRunner#should_run_handler?` rather than re-deriving its
    # own rules: whatever that method would MATCH must not be rejected
    # here, or a notification this engine can genuinely dispatch would
    # abort the run instead. That includes the role-qualified
    # "<qualifier> : <name>" form (matched on the bare name after the
    # last " : ") and a handler whose own `name:`/`listen:` is itself a
    # template - the latter is rendered against this task's own vars
    # context before comparing, and, failing that, treated as a
    # possible match rather than a miss, since its real per-host value
    # is not known until the flush.
    private def raise_unless_handler_exists(notify_name : String, task : Task, host : Host) : Nil
      return if handler_answers_to?(notify_name, task, host)

      raise HandlerNotFoundError.new(
        "The requested handler '#{notify_name}' was not found in either the main handlers list nor in the listening handlers list"
      )
    end

    private def handler_answers_to?(notify_name : String, task : Task, host : Host) : Bool
      bare_name = (idx = notify_name.rindex(" : ")) ? notify_name[(idx + 3)..] : notify_name

      # Name pass (Ansible's search_handlers_by_notification first
      # loop): a handler whose name is a template is rendered against
      # the PLAY-LEVEL variables (host-specific variables are not
      # supported in handler names). A failure makes the handler
      # UNUSABLE - a warning (deduped by exact text, like real's
      # display.warning) when it has no listen topics, then skipped -
      # NOT a "possible match": real aborts a notification that
      # matches nothing with the not-found HandlerNotFoundError
      # (live-verified vs 2.19.11).
      @handler_runner.handlers.each do |handler|
        if handler.name.includes?("{{")
          rendered = render_handler_name_play_level(handler, host, warn_on_failure: true)
          next if rendered.nil?
          return true if rendered == notify_name || rendered == bare_name
        else
          return true if handler.name == notify_name || handler.name == bare_name
        end
      end

      # Listen pass (real's second loop): a raw compare of the
      # notification against every handler's listen: topics - listen
      # topics are NOT templated here (a template topic never equals a
      # rendered notification in real either).
      @handler_runner.handlers.each do |handler|
        (handler.listen || [] of String).each do |listen_topic|
          return true if listen_topic == notify_name || listen_topic == bare_name
        end
      end

      false
    end

    # Renders a handler's templated `name:` against the PLAY-LEVEL
    # variable layers (Ansible's search_handlers_by_notification
    # templates each handler name once via
    # get_vars(play=play, task=handler) - no host-scoped variables at
    # all: play vars, play-wide role defaults/vars, vars_files, the
    # handler's own vars:, extra vars). Returns nil when the render
    # fails - the handler is then unusable - and, with
    # *warn_on_failure*, prints real's "Handler ... is unusable"
    # warning for a handler with no listen topics (live-verified vs
    # 2.19.11, byte for byte).
    @@unusable_handler_warnings = Set(String).new

    private def render_handler_name_play_level(handler : Task, host : Host, warn_on_failure : Bool = false) : String?
      substitutor = VarSubstitutor.new(vars: play_level_vars_context(handler, host), host_name: host.name)
      rendered = substitutor.substitute(handler.name, strict: true)
      rendered.includes?("{{") ? nil : rendered
    rescue ex
      if warn_on_failure && (handler.listen || [] of String).empty?
        line = "[WARNING]: Handler '#{handler.name}' is unusable because it has no listen topics and the name could not be templated (host-specific variables are not supported in handler names). The error: #{ex.message}"
        STDERR.puts line if @@unusable_handler_warnings.add?(line)
      end
      nil
    end

    # Build the base variable context (play/host/registered/task vars + facts)
    # shared by every execution path for a task.
    # Resolves and parses this play's vars_files for *host*. Cached per
    # host: the paths can be templated against that host's facts, but
    # they do not change between tasks, and re-reading a YAML file for
    # every task on every host would be pure waste.
    @vars_files_cache = Hash(String, Hash(String, JSON::Any)).new
    @vars_files_origins_cache = Hash(String, Hash(String, VarOrigin)).new

    private def flatten_handler_blocks(handlers : Array(Task)) : Array(Task)
      handlers.flat_map do |handler|
        next [handler] unless handler.block?

        children = handler.block_tasks || [] of Task
        propagate_role_context(handler, children)
        # A block:-wrapped handler belongs to its parent's handler block
        # (see Task#handler_block_id) - the flat handler list only knows
        # the expanded children.
        children.each { |child| child.handler_block_id = handler.handler_block_id }
        if when_condition = handler.when_condition
          inherit_when_condition(when_condition, handler.when_condition_list, children)
        end

        flatten_handler_blocks(children)
      end
    end

    private def run_handlers : Nil
      # Create callback for handler execution
      # This allows HandlerRunner to execute handlers without duplicating logic
      execute_callback = ->(handler : Task, host : Host) : JSON::Any {
        execute_handler_internal(handler, host)
      }
      name_resolver = ->(handler : Task, host : Host) : String {
        render_task_name_for_display(handler, host)
      }
      # A failing handler caught by ignore_errors: records ok + ignored
      # (and prints "...ignoring"), never failed - HandlerRunner needs
      # the same live resolution execute_handler_internal's own halt
      # decision uses, so a templated `ignore_errors: "{{
      # ansible_check_mode }}"` follows the run's real mode (#1112).
      ignore_errors_resolver = ->(handler : Task, host : Host) : Bool {
        resolve_task_ignore_errors(handler, host: host)
      }
      # A delegated handler's result line carries ansible's
      # `host -> delegate` label (CallbackBase.host_label reads the task
      # keyword for handlers exactly as it does for tasks - issue #1245).
      delegate_resolver = ->(handler : Task, host : Host) : String? {
        delegate_display_target(handler, host)
      }

      # Handlers whose templated name fails to render against the
      # PLAY-LEVEL variables are unusable (see
      # #render_handler_name_play_level): real never runs them (the
      # notification search skipped them at notify time), so the flush
      # must not even RESOLVE their display name - that render would
      # print the task-name template-error warning block on stderr,
      # which real never emits for a handler name.
      unusable_handlers = Set(Task).new
      if (first_host = @hosts.first?) && @handler_runner.handlers.any? { |candidate| candidate.name.includes?("{{") }
        @handler_runner.handlers.each do |handler|
          next unless handler.name.includes?("{{")
          unusable_handlers << handler if render_handler_name_play_level(handler, first_host).nil?
        end
      end

      # Withholding @halted_hosts is what --force-handlers means:
      # HandlerRunner skips a notified handler for any host in the set it
      # gets, so leaving them out lets a FAILED host still flush its
      # handlers. Ansible keeps failed=1 and rc=2 either way - the flag
      # only decides whether the handler runs.
      #
      # It never rescues an UNREACHABLE host, though: ansible's
      # force_handlers lifts the skip for _failed_hosts only, and a host
      # the connection lost is out of the play entirely, so its handlers
      # never flush even under the flag (live-verified vs 2.21.6,
      # issue #1704). Keeping @unreachable_hosts in the skip set always
      # is what says so - without it the handler dials the dead host a
      # second time and books a SECOND unreachable in the recap
      # (unreachable=2 where ansible recaps 1).
      #
      # The predicate reads @halted_hosts LIVE rather than snapshotting it
      # because a handler that fails halts its host mid-flush, and ansible
      # then skips that host's remaining handlers of this same flush
      # (issue #2033). --force-handlers does not lift that: it only lets a
      # host that failed BEFORE the flush run handlers at all, so a halt
      # booked during the flush (tracked separately in
      # @flush_halted_hosts) always stops the rest.
      skip_handler_host = ->(host_name : String) : Bool {
        @unreachable_hosts.includes?(host_name) ||
        (@halted_hosts.includes?(host_name) && !@force_handlers) ||
        (@flush_halted_hosts.try(&.includes?(host_name)) || false)
      }
      previous_flush_halted_hosts = @flush_halted_hosts
      @flush_halted_hosts = Set(String).new
      begin
        @handler_runner.run(execute_callback, @results, @diff_mode, name_resolver,
          skip_handler_host, unusable_handlers, ignore_errors_resolver,
          delegate_resolver, @debugger, debug_strategy?)
      ensure
        @flush_halted_hosts = previous_flush_halted_hosts
      end
    end

    # Execute a handler (internal - called via callback)
    private def execute_handler_internal(handler : Task, host : Host) : JSON::Any
      # Build variable context. This used to hand-reassemble the ladder
      # from VariableContext.build + patch-ins for included_vars/role
      # magic vars/facts/hostvars/groups/play-host magic/connection -
      # a second, drift-prone copy of #build_vars_context (every one of
      # those patch-ins carried a "mirroring #build_vars_context" note
      # as its only guarantee of staying in sync). Route handlers
      # through the SAME builder regular tasks use: it is a strict
      # superset of what was assembled here (it additionally provides
      # inventory_hostname/group_names/role defaults+vars
      # tiers/vars_files/extra_vars/remote_user/ansible_host and the
      # "vars" self-view, which handlers never saw), preserves the
      # identical set_fact-vs-ordinary-facts precedence (base_context_
      # a_for's low tier + base_context_b_for's high tier), and benefits
      # from the same per-host base caches.
      vars_context = build_vars_context(handler, host)

      # A meta: task used as a handler is dispatched by real's strategy
      # exactly like a task-level one (the RUNNING HANDLER banner replaces
      # the TASK banner) - it never becomes a module run. Without this the
      # engine looked for a `_meta` plugin binary and died with an
      # unhandled Crystal exception for EVERY action (issue #2633).
      if handler.meta?
        return execute_meta_handler(handler, host, vars_context)
      end

      # The handler's own when: is now checked inside #execute_handler_
      # plugin_once instead of here - see that method's own comment for
      # why: checking it here, before loop resolution, evaluated it with
      # NO `item` bound at all, which mattered for a LOOPED handler whose
      # own when: references `item` (e.g. geerlingguy.ssh-chroot-jail's
      # own "add binary libs via l2chroot" handler: `when: item.l2chroot
      # is not defined or item.l2chroot`). Deferring to per-item
      # evaluation there covers both the looped and non-looped case
      # identically (the non-looped call there gets a vars_context with
      # no `item` either, same as before).

      # loop:/with_*: on a handler (e.g. linux-system-roles' journald
      # role: `loop: "{{ __journald_services }}"`, restarting each
      # service in a role-vars list) - previously entirely unhandled
      # here, so a looped handler ran its module exactly once with
      # `item` undefined instead of once per item ("Failed to restart
      # undefined.service: Unit undefined.service not found."). Mirrors
      # the essential semantics of the regular-task loop path
      # (execute_looped_task/finish_looped_task) without reusing it
      # directly - that path is wired into @results/@registered_vars/
      # display bookkeeping specific to the TASK recap, whereas a
      # handler's own accounting already happens in HandlerRunner#run
      # around this method's single return value. Resolves the same
      # loop sources a regular task's own resolution chain does, minus
      # with_fileglob (needs a delegate host + shared substitutor a
      # handler has no equivalent concept of). with_first_found: WAS
      # omitted for the same (stated) reason, but its exhaustion is a
      # hard task failure in Ansible - the handler ran its module once
      # with `item` unbound instead (live-verified vs 2.19.11: a
      # with_first_found: handler whose only candidate is missing fails
      # with the bare lookup-failure [ERROR] block, recap failed=1,
      # issue #12) - so it now resolves through the same
      # LoopLookupError channel every other funnel uses.
      # resolve_loop_items_or_raise: round174 matrix scenario 10 - a
      # genuinely undefined loop: source fails the handler itself
      # (returned via when_error_result, the same shape execute_handler_
      # plugin_once's own when: WhenEvaluationError rescue already
      # returns - flows through the normal handler result pipeline:
      # halt_if_failed/notify/display below, or execute_handler_loop's
      # per-item aggregation for a looped handler).
      # NB: the failure must NOT early-return here. Everything below this
      # point (halt_if_failed, the handler-notifies-handler forwarding,
      # display/stats) is what makes a failed handler actually mark the
      # run as failed - returning the result directly instead of letting
      # it flow through skipped all of that, so the handler printed its
      # failure and recapped failed=1 while the process still exited 0
      # with a "Playbook execution complete" banner (caught by
      # when_strict_undefined_five_sites_spec.cr's handler example).
      loop_items = nil
      when_error = nil
      # Ansible templates each loop item before binding it, so an authored
      # static list (`loop: ["{{ install_caddy_home }}/caddy"]`) binds - and
      # displays - the rendered value, never the raw `{{ }}` source
      # (wittdennis.install_caddy's "Delete Caddy downloads" handler, issue
      # #2276). The regular-task path already renders items this way
      # (execute_looped_task); the handler path rendered them only inside the
      # with_items:-flatten branch, so a plain looping handler leaked its raw
      # template text into the `(item=...)` label.
      item_render_skipped = false
      # Whether *when_error* came out of the loop-ITEM render rather than the
      # source/delegate resolution: that failure prints real's loop-error
      # [ERROR] chain (emit_loop_error_chain + loop_error_result), the same
      # shape a regular task's looped render failure has.
      item_render_failed = false
      begin
        # Loop-source resolution sees the alias-free snapshot (Ansible's own scoping - see #synthesize_legacy_ssh_aliases).
        loop_vars_context = loop_source_vars_context(handler, host, vars_context)
        loop_items = resolve_loop_items_or_raise(handler, host, loop_vars_context) do
          handler.loop_items ||
            resolve_first_found(handler, host, loop_vars_context) ||
            resolve_loop_template(handler, loop_vars_context) ||
            resolve_loop_nested(handler, loop_vars_context, host.name) ||
            resolve_loop_together(handler, loop_vars_context, host.name) ||
            resolve_loop_flattened(handler, loop_vars_context, host.name) ||
            resolve_loop_subelements(handler, loop_vars_context) ||
            resolve_loop_filetree(handler, host, loop_vars_context)
        end
        if items = loop_items
          begin
            loop_items = with_loop_source_site(handler) do
              render_loop_items_strict_or_raise(handler, items, loop_vars_context, host,
                [] of Array(Array(String)), VarSubstitutor.take_loop_source_fact_tether, emit_when_error: false)
            end
            item_render_skipped = loop_items.nil?
          rescue ex : WhenEvaluationError
            # A loop item that cannot be rendered fails the handler before any
            # iteration runs, with the same prefixed msg + caused-by chain a
            # regular task's looped render failure prints (execute_looped_
            # task's own WhenEvaluationError rescue).
            prefixed = ex.message.to_s.starts_with?("Task failed: ") ? ex.message.to_s : "Task failed: #{ex.message}"
            emit_loop_error_chain(handler, prefixed, host, ex.cause_origin, ex.failing_item_index)
            when_error = WhenEvaluationError.new(prefixed)
            item_render_failed = true
          rescue ex : LoopLookupError
            emit_loop_source_error_block(handler, ex)
            when_error = ex
          end
        end
      rescue ex : LoopTypeError | LoopLookupError
        # A loop source that IS defined but resolves to a non-list (or a
        # lookup term of the wrong type): real fails the handler at task
        # finalization with its own [ERROR] block and a BARE registered
        # msg, before any when: can shield it (round 5410000, live-
        # verified vs 2.19.11 for the task shape; when_error_result's
        # LoopTypeError/LoopLookupError branch keys the corresponding
        # result shape for the handler's own failure pipeline below).
        emit_loop_source_error_block(handler, ex)
        when_error = ex
      rescue ex : WhenEvaluationError
        when_error = ex
      end

      result = if ex = when_error
                 item_render_failed ? loop_error_result(ex, handler) : when_error_result(ex, handler, host, pre_keyword_failure: true)
               elsif item_render_skipped
                 # Strict item rendering failed while the handler's own
                 # when: evaluates False without `item` bound: real checks
                 # the conditional before templating the loop list, so this
                 # is a plain skip (the same rule execute_looped_task's nil
                 # return takes), never a failure.
                 puts Krikri::Oneline.skip_line(host.name,
                   skipped_line_suffix_for(handler, host, handler.when_condition, no_log: skipped_no_log?(handler, vars_context))).colorize(:cyan)
                 JSON.parse({
                   "changed" => false,
                   "failed"  => false,
                   "skipped" => true,
                 }.to_json)
               elsif items = loop_items
                 if handler.include_tasks?
                   execute_handler_include_loop(handler, host, vars_context, items)
                 else
                   execute_handler_loop(handler, host, vars_context, items)
                 end
               else
                 execute_handler_plugin_once(handler, host, vars_context)
               end

      # A handler's set_fact: must land in the executor's fact stores
      # exactly like a regular task's - the action plugin returns the
      # facts in the result's "ansible_facts" key and the regular-task
      # path merges them in #finish_single_task, but this handler path
      # never did, so a fact set by a handler was invisible to every
      # later task on the host (after a meta: flush_handlers, in the
      # next play, and to handlers later in the same flush) -
      # ansible-playbook keeps all of them visible. merge_ansible_facts
      # is a no-op for every non-set_fact module result (no
      # "ansible_facts" key), so this is safe unconditionally; looped
      # handlers merge per item inside #execute_handler_loop.
      merge_ansible_facts(host, result, handler.module_name.ends_with?("set_fact"), handler)

      # An SSH-transport-level failure (unreachable: true on the result -
      # the reboot handler whose host never came back, where the
      # post-timeout tmpdir cleanup is what failed over ssh) is Ansible's
      # UNREACHABLE for a handler too, not a failed-or-ok handler: it is
      # booked exactly the way finish_single_task books a regular task's
      # (fatal report, unreachable count, host halted), and a counted
      # marker keeps HandlerRunner's own recording step from displaying
      # and recounting it as ok.
      if unreachable_task_result?(result)
        report_unreachable(handler, host, result["stderr"]?.try(&.as_s?), no_log: resolve_task_no_log(handler, vars_context))
        @unreachable_hosts << host.name unless handler.ignore_unreachable?
        return JSON.parse({
          "changed"                     => false,
          "handler_unreachable_counted" => true,
        }.to_json)
      end

      # A handler can itself notify: further handlers (robertdebock.
      # auditd's own "Run augenrules" -> notify: "Load rules" ->
      # Ansible runs "Load rules" within the SAME flush_handlers pass,
      # since HandlerRunner#run's @handlers.each iterates in definition
      # order and "Load rules" is defined after "Run augenrules" - by
      # the time the loop reaches it, the notification has already
      # been attached to that copy by HandlerRunner#notify's flush-time
      # attachment, no restructuring of #run needed. Previously
      # entirely unhandled - only a regular TASK's own notify: was ever
      # forwarded to HandlerRunner, so a handler-to-handler notify
      # silently dropped the second handler ("Load rules" never ran,
      # `augenrules --load` never re-applied the just-regenerated
      # rules).
      changed = Krikri.result_changed_flag(result)
      # A handler's own result goes through the same strategy branch as a
      # task's, so a failed handler notifies nothing else either.
      if changed && !Krikri.result_failed_flag(result) && (notify_list = handler.notify)
        notify_handlers(handler, host, notify_list)
      end

      # A failed handler halts the rest of the play for this host, same
      # as a failed regular task (Ansible: an unrescued handler
      # failure aborts the host's play run) - every other execution path
      # in this file (execute_looped_task, execute_include_tasks, the
      # plain-task path, etc.) calls halt_if_failed, but this one never
      # did. robertdebock.unbound's own `./configure --enable-systemd`
      # handler genuinely fails on stock Ubuntu 22.04 (libsystemd-dev
      # not installed - a real external role/environment gap, reproduces
      # on ansible-playbook too, which correctly stops right there)
      # - krikri-playbook instead kept running every task after the
      # `meta: flush_handlers` that triggered it, diverging from
      # Ansible's own recap (extra ok:/changed:/failed: entries for
      # tasks Ansible never even attempted).
      halt_if_failed(handler, host, Krikri.result_failed_flag(result), ignore_errors: resolve_failure_ignore_errors(handler, result, host: host))

      result
    end

    # A handler whose action is `meta:` - real's _execute_meta with the
    # handler as the task: the flush_handlers refusal aborts the run, a
    # skipped when: prints the meta-shaped skipping line (no recap
    # bucket), and nothing is ever uploaded or displayed as a result.
    private def execute_meta_handler(handler : Task, host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any
      validate_meta_action(handler)
      if meta_ignores_when?(handler)
        warn_meta_when_unsupported(handler)
        execute_meta(handler, host, handler_context: true)
        return meta_handler_result
      end
      begin
        passes = when_passes?(handler, vars_context, host, defer_stats: true)
      rescue ex : WhenEvaluationError
        # Same fatal shape a task-level meta: gets: real's strategy
        # evaluates the conditional itself and lets the raise escape the
        # whole run.
        raise meta_when_fatal(handler, host, ex)
      end
      execute_meta(handler, host, handler_context: true) if passes
      meta_handler_result
    end

    # The handler-side twin of a meta: result: no display line, no recap
    # bucket, nothing for HandlerRunner#record_handler_result to count
    # (real's meta handler prints only its banner/META line).
    private def meta_handler_result : JSON::Any
      JSON.parse(%({"meta_handler": true}))
    end

    # Runs *handler*'s module once per *loop_items* entry (item/loop_var
    # bound in a per-iteration copy of *vars_context*, matching a regular
    # task's own loop binding), printing each item's own result line and
    # returning one aggregate result (changed: true if any item changed,
    # failed: true if any item failed) - HandlerRunner#run's own
    # display/stats step is then a no-op on the boolean summary alone,
    # not a second full display pass, via the `already_displayed` marker.
    private def execute_handler_loop(
      handler : Task,
      host : Host,
      base_vars_context : Hash(String, JSON::Any),
      loop_items : Array(JSON::Any),
    ) : JSON::Any
      if handler.loop_items_needs_flatten?
        # Items arrive already rendered by the loop-item pass in
        # #execute_handler_internal (the same order execute_looped_task uses),
        # so only with_items:'s one-level flattening is left here.
        loop_items = flatten_with_items_one_level(loop_items)
      end
      loop_var = handler.loop_var
      index_var = handler.index_var
      any_changed = false
      any_failed = false
      executed_count = 0
      oneline_results = [] of JSON::Any
      # A looped handler whose host dies at the SSH transport level on any
      # item is Ansible's UNREACHABLE for the whole handler (the raised
      # AnsibleConnectionFailure escapes the loop), never a failed item -
      # same rule execute_handler_internal applies to a non-looped
      # handler, and the same one the regular looped-task path books. The
      # first such result supplies the report's ssh detail; the entries
      # collected here are the aggregate's registered `results`.
      any_unreachable = false
      unreachable_result : JSON::Any? = nil
      unreachable_entries = [] of JSON::Any

      # An empty loop: source (e.g. cloudalchemy.cortex's "reload cortex
      # services" handler looping over `cortex_services | dict2items`
      # when cortex_all_in_one: leaves that dict empty) skips the whole
      # handler in Ansible ("All items skipped") rather than running
      # zero times silently - found via a real ok/skipped-count off-by-
      # one against ansible-playbook. Without this, the handler fell
      # through to the empty loop below, never printed a "skipping:"
      # line, and #record_handler_result's already_displayed branch
      # counted the no-op result as "ok" instead of "skipped".
      if loop_items.empty?
        # Same lazy module resolution Ansible does (see
        # execute_looped_task's own comment): with zero items the
        # handler's module is never resolved, so an unimplemented module
        # behind an empty loop is a plain skip, not an
        # unavailable-modules exit-code report.
        puts Krikri::Oneline.skip_line(host.name).colorize(:cyan)
        return JSON.parse({
          "changed" => false,
          "failed"  => false,
          "skipped" => true,
        }.to_json)
      end

      loop_items.each_with_index do |item, idx|
        vars_context = base_vars_context.dup
        vars_context["item"] = item
        vars_context[loop_var] = item if loop_var
        vars_context["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
        if index_var
          vars_context[index_var] = JSON::Any.new(idx.to_i64)
          vars_context["ansible_index_var"] = JSON::Any.new(index_var)
        end

        result = execute_handler_plugin_once(handler, host, vars_context)
        merge_ansible_facts(host, result, handler.module_name.ends_with?("set_fact"), handler)
        # A transport-level item is ansible's per-item `failed:` line but
        # UNREACHABLE in shape and booking, never the raw
        # `_connection_failure` payload shown as a plain FAILED! with
        # failed=1 (issue #1663). Same rendering execute_looped_task
        # gives a looped task's unreachable item; the aggregate below
        # closes the handler with the loop's own UNREACHABLE fatal.
        if unreachable_task_result?(result)
          any_unreachable = true
          unreachable_result ||= result
          unless Krikri::Oneline.enabled? || resolve_task_no_log(handler, base_vars_context)
            unreachable_msg = unreachable_loop_item_msg(result, base_vars_context, host)
            ResultDisplay.flush_task_deprecation_capture_for_display
            ErrorBlock.emit(ResultDisplay.loop_unreachable_error_node(
              unreachable_msg,
              ResultDisplay.error_origin_context(handler),
              local_origin: PluginManager.local_connection?(host, base_vars_context),
            ))
            dump = JSON::Any.new({
              "ansible_loop_var" => JSON::Any.new(loop_var || "item"),
              "changed"          => JSON::Any.new(Krikri.result_changed_flag(result)),
              "msg"              => JSON::Any.new(unreachable_msg),
              "unreachable"      => JSON::Any.new(true),
            })
            append_loop_item_bindings(handler, dump.as_h, item, idx)
            puts "failed: [#{host.name}] (item=#{include_item_display_label(handler, item, vars_context, host)}) => #{ResultDisplay.python_json_dump(dump)}".colorize(:red)
            unreachable_entries << unreachable_loop_entry(dump)
          end
          next
        end
        # The oneline callback's aggregate dump needs every iterated item's
        # result (skipped ones included) - collected here, shaped like the
        # task-loop path's registered entries (private-key strip plus the
        # loop bindings).
        if Krikri::Oneline.enabled?
          entry = result.as_h.dup
          strip_private_result_keys(entry)
          entry[loop_var || "item"] = item unless item.raw.nil?
          entry["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
          if index_var
            entry[index_var] = JSON::Any.new(idx.to_i64)
            entry["ansible_index_var"] = JSON::Any.new(index_var)
          end
          oneline_results << JSON::Any.new(entry)
        end
        next if result["skipped"]?.try(&.as_bool)

        executed_count += 1
        any_changed ||= Krikri.result_changed_flag(result)
        any_failed ||= Krikri.result_failed_flag(result)
        TaskExecutor.flush_deferred_finalization_error_block(result)
        ResultDisplay.display_result(host, result, resolve_task_diff_mode(handler, base_vars_context), item_label: include_item_display_label(handler, item, vars_context, host), ignore_errors: resolve_task_ignore_errors(handler, base_vars_context), no_log: resolve_task_no_log(handler, base_vars_context), module_name: handler.module_name, delegate_target: delegate_display_target(handler, host, base_vars_context), source_task: handler, loop_item: item, loop_var_name: loop_var, loop_index_var: index_var, loop_index: idx)
      end

      # A loop with any transport-level item is the handler's UNREACHABLE
      # report, shaped like ansible's: the loop aggregate's own fatal
      # (`msg: "All items completed"`, the converted per-item entries in
      # `results`, `unreachable: true`) - or, where that closure would
      # echo what no_log exists to hide (and for the oneline callback,
      # which renders one line per host), the plain single-task report.
      # Booking matches execute_handler_internal's own branch, and the
      # counted marker keeps HandlerRunner's recording step from
      # displaying and recounting it as ok.
      if any_unreachable
        handler_no_log = resolve_task_no_log(handler, base_vars_context)
        delegate_target = delegate_display_target(handler, host, base_vars_context)
        if Krikri::Oneline.enabled? || handler_no_log
          report_unreachable(handler, host, unreachable_result.try(&.["stderr"]?.try(&.as_s?)), no_log: handler_no_log, delegate_target: delegate_target)
        else
          fatal_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
          fatal_json = JSON::Any.new({
            "changed"     => JSON::Any.new(false),
            "msg"         => JSON::Any.new("All items completed"),
            "results"     => JSON::Any.new(unreachable_entries),
            "unreachable" => JSON::Any.new(true),
          })
          puts "fatal: [#{fatal_label}]: UNREACHABLE! => #{ResultDisplay.python_json_dump(fatal_json)}".colorize(:red)
          if handler.ignore_unreachable?
            @results[host.name]["ok"] += 1
            @results[host.name]["ignored"] += 1
            puts "...ignoring".colorize(:cyan)
          else
            @results[host.name]["unreachable"] += 1
            @halted_hosts << host.name
          end
        end
        @unreachable_hosts << host.name unless handler.ignore_unreachable?
        return JSON.parse({
          "changed"                     => false,
          "handler_unreachable_counted" => true,
        }.to_json)
      end

      # A looped handler whose every item was skipped (per-item when:,
      # or a plugin-voluntary skip) aggregates to a SKIPPED result, not
      # an ok one - without this, the aggregate below carried no
      # "skipped" flag, so #record_handler_result's already_displayed
      # branch booked ok=1 and the recap over-counted ok by one.
      # Verified live against ansible-playbook (2.19.11): it prints a
      # bare trailing "skipping: [host]" line after the per-item skips
      # and books skipped=1 - found via robertdebock.dovecot
      # round970454 ("Copy sample configuration", when:-gated on
      # Archlinux, so all 27 items skip on Ubuntu): krikri finished
      # ok=9/skipped=1 where Ansible finished ok=8/skipped=2. Same
      # rule as the regular-task loop path in execute_looped_task's own
      # executed_count == 0 branch.
      if executed_count == 0
        connection_host = host.name
        puts Krikri::Oneline.skip_line(connection_host).colorize(:cyan)
        return JSON.parse({
          "changed" => false,
          "failed"  => false,
          "skipped" => true,
        }.to_json)
      end

      # The oneline callback's single per-host aggregate line for a looped
      # handler - same shape the looped-task path renders (results array
      # plus the "All items completed"/"One or more items failed" msg).
      if Krikri::Oneline.enabled?
        aggregate = {
          "results" => JSON::Any.new(oneline_results),
          "skipped" => JSON::Any.new(false),
          "changed" => JSON::Any.new(any_changed),
          "msg"     => JSON::Any.new(any_failed ? "One or more items failed" : "All items completed"),
        } of String => JSON::Any
        aggregate["failed"] = JSON::Any.new(true) if any_failed
        ResultDisplay.display_result(host, JSON::Any.new(aggregate), resolve_task_diff_mode(handler, base_vars_context), no_log: resolve_task_no_log(handler, base_vars_context), module_name: handler.module_name, source_task: handler)
      else
        # A looped handler with ignore_errors: that had at least one item
        # fail prints a single bare `...ignoring` after the per-item
        # lines - Ansible prints it once for the whole handler, not per
        # item (issue #1112; same rule the looped-task path's
        # finish_looped_task applies).
        # A debug: loop closes with its aggregate fatal, as a task's does.
        puts %(fatal: [#{host.name}]: FAILED! => {"msg": "One or more items failed"}).colorize(:red) if any_failed && debug_module?(handler) && !resolve_task_no_log(handler, base_vars_context)
        puts "...ignoring".colorize(:red) if any_failed && resolve_task_ignore_errors(handler, base_vars_context)
      end

      JSON.parse({
        "changed"           => JSON::Any.new(any_changed),
        "failed"            => JSON::Any.new(any_failed),
        "already_displayed" => JSON::Any.new(true),
      }.to_json)
    end

    # Resolves *handler*'s include_tasks: file against *vars_context*,
    # reads and parses it. Returns {resolved_path, tasks, failed}: on a
    # missing file or a non-list file the fatal shape real prints is
    # emitted, the failure counted and the host halted INSIDE here (the
    # caller only marks its result so HandlerRunner's own recording step
    # stands down - see the include branch's comment), with *failed*
    # true and *tasks* empty.
    #
    # The two fatal shapes are live-verified for a HANDLER's
    # include_tasks: and are byte-identical to the regular-task path's:
    #   missing file  -> the 2.21 "[ERROR]: Unable to retrieve file
    #                    contents ..." block on STDOUT plus
    #                    {"changed": false, "msg": ...}
    #                    (fail_include_tasks_file_not_found)
    #   non-list file -> "[ERROR]: included task files must contain a list
    #                    of tasks" with the file's Origin context, plus a
    #                    changed+msg fatal line (shared with the
    #                    regular-task path via #fail_include_non_list)
    private def load_handler_include_file(handler : Task, host : Host, vars_context : Hash(String, JSON::Any)) : {String, Array(Task), Bool}
      path_substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      file_rel = with_include_tasks_path_site(handler) do
        path_substitutor.substitute(handler.include_file.as(String))
      end
      resolved_path = PlaybookParser.resolve_include_path(file_rel, handler.include_file_dir.as(String), File.expand_path(@playbook_dir))

      unless File.exists?(resolved_path)
        fail_include_tasks_file_not_found(handler, host, resolved_path)
        return {resolved_path, [] of Task, true}
      end

      text = Vault.maybe_decrypt(File.read(resolved_path))
      UnsafeValues.mark_yaml_text(text, resolved_path)
      yaml = YAML.parse(text)
      # A comment-only (or entirely blank) tasks file is a valid include
      # whose task list is empty - the include statement itself still
      # displays its `included:` line (live-verified vs 2.19.11). Only a
      # file that parses to a non-list VALUE is real's
      # "included task files must contain a list of tasks" refusal.
      return {resolved_path, [] of Task, false} if yaml.raw.nil?
      unless yaml.as_a?
        # Same 2.21.6 fatal shape the regular-task path emits - the
        # [ERROR] block with the file's own Origin and a changed+msg dump
        # (see #fail_include_non_list).
        fail_include_non_list(handler, host, resolved_path)
        return {resolved_path, [] of Task, true}
      end

      inherited = Play.new("", "")
      inherited.become = handler.become?
      inherited.become_user = handler.become_user
      inherited.no_log_scope = handler.no_log_parent_scope
      # A comment-only (or entirely blank) tasks file parses to an empty
      # task list - the include statement itself still displays its
      # `included:` line (live-verified vs 2.19.11), only its task list
      # is empty.
      included_tasks = PlaybookParser.parse_tasks(yaml.as_a, inherited, "task in included #{resolved_path}", File.dirname(resolved_path), role_path: handler.role_path, playbook_dir: @playbook_dir, source_file: File.expand_path(resolved_path), source_map: YamlSourceMap.scan(text), handler: true)
      # Handlers - and everything a handler pulls in - are exempt from
      # tag selection (Ansible runs a notified `never`-tagged handler
      # under a plain invocation, and a never task inside a handler's
      # own include_tasks: file ran under --tags zzz - live-verified vs
      # 2.19.11). Stamped here so #filter_runtime_loaded skips selection
      # for this list AND for any further include below it.
      mark_tag_exempt(included_tasks)
      propagate_role_context(handler, included_tasks)
      # The handler statement's own vars: reach the loaded tasks at
      # ansible-core's include-params tier, exactly like a regular
      # include_tasks: (real's loader registers the same IncludedFile, so the
      # handler form gets Task#get_include_params too). Without this the
      # handler's `vars:` only rendered into the handler's own context and a
      # set_fact of the same name won inside the included file.
      propagate_include_task_vars(handler, included_tasks)
      # A handler's include_tasks: inherits the handler's own loop binding
      # exactly like a regular task's include does - through the one shared
      # binder every run-time include path uses. Missing here, the loaded
      # file's tasks saw NO item/loop_var at all, so pgvillage.keepalived's
      # delegated restart failed with "'keepalived_restart_host' is
      # undefined" (issue #2480).
      propagate_include_loop_binding(handler, vars_context, included_tasks)

      {resolved_path, included_tasks, false}
    end

    # A LOOPED handler include_tasks: (`include_tasks: "{{ item }}"` +
    # `loop:`). Real's shape (live-verified vs 2.19.11): the RUNNING
    # HANDLER banner prints ONCE, then EVERY iteration's
    # `included: <path> for <host> => (item=...)` line prints, and only
    # then do the iterations' included tasks run in order - the same
    # two-phase shape the regular-task looped include implements in
    # #execute_include_tasks (the old per-item interleave printed each
    # iteration's tasks before the next iteration's included: line).
    # Each iteration counts as one `ok` in the recap.
    private def execute_handler_include_loop(
      handler : Task,
      host : Host,
      base_vars_context : Hash(String, JSON::Any),
      loop_items : Array(JSON::Any),
    ) : JSON::Any
      if handler.loop_items_needs_flatten?
        # Item rendering is loop-source-grade templating - the alias-free
        # snapshot (see #synthesize_legacy_ssh_aliases), not the full
        # per-iteration context below.
        unsafe_items = loop_items_derive_from_unsafe_data?(handler, host.name)
        # Unsafe-derived items are already rendered data - their render
        # pass would be a second render, so it is skipped.
        loop_items = flatten_with_items_one_level(
          unsafe_items ? loop_items : loop_items.map { |item| deep_render_item(item, loop_source_vars_context(handler, host, base_vars_context), host.name, strict: false) }
        )
        mark_unsafe_loop_items(loop_items) if unsafe_items
      end
      loop_var = handler.loop_var
      index_var = handler.index_var

      if loop_items.empty?
        puts Krikri::Oneline.skip_line(host.name).colorize(:cyan)
        return JSON.parse({
          "changed" => false,
          "failed"  => false,
          "skipped" => true,
        }.to_json)
      end

      looped_when_failed = false
      any_iteration_ran = false
      deferred_iterations = [] of Array(Task)

      loop_items.each_with_index do |item, idx|
        vars_context = base_vars_context.dup
        # loop_control.loop_var REPLACES "item" - ansible-core binds
        # the item ONLY under the custom name (see the task-loop sites in
        # executor_loops.cr).
        if loop_var
          vars_context[loop_var] = item
        else
          vars_context["item"] = item
        end
        vars_context["ansible_loop_var"] = JSON::Any.new(loop_var || "item")
        if index_var
          vars_context[index_var] = JSON::Any.new(idx.to_i64)
          vars_context["ansible_index_var"] = JSON::Any.new(index_var)
        end

        # The include statement's own when: is evaluated PER ITEM with
        # `item` bound (the non-looped path gets the same check inside
        # #execute_handler_plugin_once, which this loop path bypasses).
        if handler.when_condition
          begin
            when_result = evaluate_when_items(handler, vars_context, host)
          rescue WhenEvaluationError
            looped_when_failed = true
            next
          end
          unless when_result
            # A raw-truthy no_log that resolves false still censors the
            # item result, so its label is lost before real renders it (see
            # #skipped_loop_item_censored_label) - ask for the label only
            # when nothing censors it.
            shown = skipped_loop_item_censored_label(handler, vars_context) ||
                    include_item_display_label(handler, item, vars_context, host)
            suffix = " => (item=#{shown}) "
            unless Krikri::Oneline.enabled?
              # Real dumps a handler's skipped item module-keyed just like a
              # task's, so an include handler's line carries the full cleaned
              # skip result instead of the debug-shaped {false_condition}
              # (issue #2894).
              puts "skipping: [#{host.name}]#{suffix}#{skipped_line_suffix_for(handler, host, handler.when_condition, item, handler.index_var, idx, no_log: skipped_no_log?(handler, vars_context))}".colorize(:cyan)
            end
            next
          end
        end

        resolved_path, included_tasks, load_failed = load_handler_include_file(handler, host, vars_context)
        if load_failed
          return JSON.parse({"changed" => false, "failed" => true, "handler_include_failure" => true}.to_json)
        end

        # Ansible's v2_playbook_on_include adds the ` => (item=...)`
        # suffix only `if label:` - the label OBJECT's Python truthiness -
        # so a falsy handler loop item ({}, 0, "", None) prints the
        # included: line bare (live-verified vs 2.19.11; same callback as
        # the include_tasks lines).
        item_label = include_item_display_label(handler, item, vars_context, host)
        label_obj = handler.loop_label ? JSON::Any.new(item_label) : item
        suffix = Krikri.python_falsy?(label_obj) ? "" : " => (item=#{item_label})"
        puts "included: #{resolved_path} for #{host.name}#{suffix}".colorize(:cyan)
        @results[host.name]["ok"] += 1
        any_iteration_ran = true
        deferred_iterations << included_tasks
      end

      if looped_when_failed
        # One aggregate failure for the whole looped include, not one per
        # raising item (same rule #execute_include_tasks' loop branch
        # applies; that path's comment carries the byte-verification).
        # A raising when: predates keyword post-validation, so only a
        # literal ignore_errors: applies (Task#ignore_errors_before_
        # keyword_templating?).
        if handler.ignore_errors_before_keyword_templating?
          @results[host.name]["ok"] += 1
          @results[host.name]["ignored"] += 1
        else
          @results[host.name]["failed"] += 1
        end
      elsif !any_iteration_ran
        # A looped handler's all-items-skipped aggregate is display-dumped
        # like any looped task's (issue #2894).
        puts Krikri::Oneline.skip_line(host.name,
          Krikri::ResultDisplay.skip_line_suffix_all_skipped(no_log: skipped_no_log?(handler, base_vars_context))).colorize(:cyan)
        @results[host.name]["skipped"] += 1
      end

      # The two-phase run: every iteration's included: line printed above,
      # now the iterations' task lists run in order - all inside the
      # handler flush, so their banners are "RUNNING HANDLER [...]" (see
      # @in_handler_flush's own comment).
      previous_flush_banner = @in_handler_flush
      @in_handler_flush = true
      begin
        deferred_iterations.each do |included_tasks|
          run_task_list(included_tasks, host)
        end
      ensure
        @in_handler_flush = previous_flush_banner
      end

      # Every iteration's ok/skip/failure was booked into @results
      # directly above - handler_include_counted makes HandlerRunner's
      # recording step stand down entirely (a second update_stats pass
      # would double-count the include iterations).
      JSON.parse({
        "changed"                 => JSON::Any.new(false),
        "failed"                  => JSON::Any.new(looped_when_failed),
        "handler_include_counted" => JSON::Any.new(true),
      }.to_json)
    end

    # The retry wrapper around the single-attempt body: a handler with
    # until:/retries:/delay: retries exactly like a regular task - real
    # prints the FAILED - RETRYING callback lines under the handler's own
    # banner and stamps the attempts key on the final registered result
    # (issue #620, live-verified vs real ansible-playbook). Kept here
    # rather than in execute_handler_internal so a looped handler retries
    # each loop item independently, the way Ansible's per-item attempt
    # loop does. No check-mode guard: real's handler attempt loop runs
    # under --check too (issue #1175, live-verified vs 2.21.6: a handler
    # with until:/retries: prints FAILED - RETRYING lines and a fatal
    # with the attempts key in check mode).
    private def execute_handler_plugin_once(handler : Task, host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any
      if (plan = retry_plan(handler)) && !handler_skipped_before_attempt?(handler, host, vars_context)
        result = run_until_retries(handler, host, vars_context, plan[0],
          attempt_body: -> { execute_handler_plugin_attempt(handler, host, vars_context) },
          retry_attempts: plan[1], retry_delay: plan[2])
        # A handler attempt always returns a result (never nil), but the
        # shared core is typed for the regular-task body's nilable return.
        return result || JSON.parse({"changed" => false, "failed" => false}.to_json)
      end

      execute_handler_plugin_attempt(handler, host, vars_context)
    end

    # A handler whose own when: raises gets the same two-level [ERROR]
    # chain a regular task's does, printed under the RUNNING HANDLER
    # banner and ahead of the fatal line (live-verified vs 2.21.6, issue
    # #2181: lean_delivery.sonarqube's "Show logs" handler raises in
    # check mode because its uri_result never registered a content key).
    # A looped handler's chain prints once, before its per-item failed
    # lines, since emit_when_error_chain dedups on the whole formatted
    # text. no_log does not suppress it - real prints the chain and
    # censors only the result.
    private def handler_when_error_result(ex : WhenEvaluationError, handler : Task, host : Host) : JSON::Any
      unless Krikri::Oneline.enabled?
        emit_when_error_chain(handler, ex.message || "", host, cause_text: ex.cause_text)
      end
      when_error_result(ex, handler, host, pre_keyword_failure: true)
    end

    # Real skips a when:-false handler before its attempt loop ever starts,
    # so the skipped result carries no attempts key and no FAILED - RETRYING
    # line (live-verified vs real ansible-playbook). A when: that raises is
    # likewise a single fatal result, never retried; the attempt body reports
    # it itself, so this only tells the caller to bypass the retry loop.
    private def handler_skipped_before_attempt?(handler : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Bool
      return false unless handler.when_condition
      !evaluate_when_items(handler, vars_context, host)
    rescue WhenEvaluationError
      true
    end

    # The actual single-execution body every handler run (looped or not)
    # goes through - unchanged from before loop: support was added, just
    # extracted so execute_handler_loop can call it once per item.
    private def execute_handler_plugin_attempt(handler : Task, host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any
      # delegate_to: on a handler runs its module over the DELEGATE's
      # connection while the handler stays booked on the notified host -
      # the same rule a regular task follows (issue #1245, live-verified
      # against ansible-core 2.21.6: `ok: [host1 -> helper]`, and a
      # handler delegated to a local host runs even when the notifying
      # host itself is unreachable over ssh). Resolved before the when:
      # gate because real templates delegate_to: first.
      exec_host = begin
        resolve_delegate_host(handler, host, vars_context, strict: true)
      rescue ex : WhenEvaluationError
        return when_error_result(ex, handler, host, pre_keyword_failure: true)
      end
      dispatch_vars = exec_host == host ? vars_context : delegated_dispatch_vars(host, exec_host, vars_context)

      # Same connection-plugin resolution a regular task gets (see
      # execute_task_once's own check): a fired handler whose connection
      # type resolves to nothing fails the handler, not a silent SSH
      # fallback. A resolved Python connection plugin this engine cannot
      # execute fails it too - the handler must not run over a transport
      # the plugin never chose (issues #1541, #1658).
      if (conn_type = dispatch_vars["ansible_connection"]?.try(&.as_s?)) &&
         PluginManager.connection_plugin_not_found?(conn_type, PluginManager.playbook_dir_from(dispatch_vars))
        return JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => "Task failed: the connection plugin '#{conn_type}' was not found",
        }.to_json)
      end
      if (conn_type = dispatch_vars["ansible_connection"]?.try(&.as_s?)) &&
         PluginManager.connection_plugin_unsupported?(conn_type, PluginManager.playbook_dir_from(dispatch_vars))
        return JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => PluginManager.connection_plugin_execution_failure(conn_type),
        }.to_json)
      end

      # A fired handler makes a connection just like a regular task, so the
      # same connection-time shell-plugin failure applies (see
      # execute_task_once, issue #2879).
      if message = shell_plugin_failure_message(dispatch_vars)
        return JSON.parse({"changed" => false, "failed" => true, "msg" => message}.to_json)
      end

      # An unavailable-module handler (see Task#unavailable_module - a
      # module this engine hasn't implemented, e.g. a role's
      # kubernetes.core.helm_repository handler) skips exactly like a
      # when:-false handler instead of reaching the plugin dispatch
      # below, which has no plugin binary to find and crashed the whole
      # run outright ("Plugin binary not found: <module>", unhandled
      # exception, rc=1, no PLAY RECAP) - the same
      # hard-crash-instead-of-graceful-skip shape the regular-task path
      # guards against in #when_passes? (that guard is why regular
      # unavailable-module tasks skip). Mirrors that guard's one
      # exception too: an unavailable module backed by a role-private
      # `library/<name>.py` source CAN run (PythonModuleRunner), so it
      # falls through to normal dispatch. A genuinely-reached handler is
      # recorded into reachable_unavailable_modules so an unported
      # module still fails the run's exit code the way every other
      # unavailable module does.
      #
      # Ansible also evaluates a non-looped task's `when:` BEFORE it
      # ever attempts module resolution - so a `when:` that itself raises
      # (an undefined variable, a bad attribute access) is a fatal
      # conditional error even when that same handler's module is ALSO
      # unimplemented. This used to go through
      # register_reachable_unavailable_module, whose own `rescue false`
      # swallowed that raise into "can't tell, don't count" and then
      # returned the plain skip below - turning a real fatal into a
      # silent skip (the handler-path twin of the 0.9.1175 task-path bug,
      # fixed in #when_passes?). So the when: is evaluated strictly here,
      # exactly like the available-module path below: a raise flows
      # through WhenEvaluationError to when_error_result as a real
      # failed handler; a clean false takes the skip WITHOUT registering
      # the module (Ansible never reaches module resolution for a
      # when:-false handler); only a truthy condition - or no when: at
      # all - counts as genuinely reached for the end-of-run exit-4
      # accounting.
      if handler.unavailable_module && python_module_source_for(handler).nil?
        reached = true
        if handler.when_condition
          begin
            reached = evaluate_when_items(handler, vars_context, host)
          rescue ex : WhenEvaluationError
            return handler_when_error_result(ex, handler, host)
          end
        end
        # An `action:`/`local_action:` directive handler whose module
        # name is definitively unresolvable (Task#
        # unresolvable_directive_module, issues #666 and #2836) fails
        # like a regular task when reached - ansible's lazy directive
        # resolution fails the handler itself (rc=2, "Cannot resolve
        # '...' to an action or module."), not the exit-4 unported-module
        # accounting.
        if reached && handler.unresolvable_directive_module?
          return unresolvable_directive_module_failure(handler)
        end
        # Same for an import_playbook handler (issue #762): the doc-only
        # stub module resolves and dies on the shebang check - a failed
        # handler, not the skip below, and not the exit-4 accounting
        # either.
        if reached && handler.unavailable_import_playbook? && python_module_source_for(handler).nil?
          # A free-form string arg is refused before the stub module runs
          # (issue #2782) - see import_playbook_raw_params_failure.
          return import_playbook_raw_params_failure(handler) if import_playbook_raw_params_failure?(handler)
          return import_playbook_missing_interpreter_failure(handler)
        end
        # A PowerShell module handler is the same story (issue #2443): real
        # resolves it and runs it under ansible_pwsh_interpreter, so a
        # target without pwsh fails the handler with the
        # module-interpreter-not-found action error instead of skipping it.
        if reached && (failure = powershell_interpreter_missing_result(handler, host, exec_host, vars_context))
          return apply_changed_failed_when(handler, failure, vars_context, host)
        end
        register_unavailable_module(handler, vars_context) if reached
        connection_host = host.name
        suffix = (item = vars_context["item"]?) ? " => (item=#{include_item_display_label(handler, item, vars_context, host)}) " : ""
        unless Krikri::Oneline.enabled? && item
          dump = if resolve_task_no_log(handler, vars_context)
                   Krikri::ResultDisplay.no_log_censored_suffix(debug_module?(handler) ? nil : false)
                 else
                   Krikri::ResultDisplay.skip_line_suffix(nil, item)
                 end
          puts Krikri::Oneline.skip_line(connection_host, "#{suffix}#{dump}").colorize(:cyan)
        end
        return JSON.parse({
          "changed" => false,
          "failed"  => false,
          "skipped" => true,
        }.to_json)
      end

      # Evaluate the handler's own when: here (not in #execute_handler_
      # internal, before loop resolution) - Ansible skips a
      # notified handler whose condition is false (e.g. os_hardening's
      # "Restart auditd via service" handler is gated on os_family ==
      # 'RedHat'), and for a LOOPED handler, evaluates that condition
      # ONCE PER ITEM with `item` bound, exactly like a regular task's
      # own per-iteration when:. Checking it earlier (before the loop
      # even resolved) meant a per-item condition referencing `item`
      # (`when: item.l2chroot is not defined or item.l2chroot`) always
      # saw an UNBOUND item, so `item.l2chroot is not defined` was
      # trivially true regardless of any individual item's real value -
      # every item ran unconditionally. Found benchmarking round168's
      # geerlingguy.ssh-chroot-jail on Ubuntu 22.04 ("add binary libs via
      # l2chroot" ran l2chroot against /usr/bin/which despite its own
      # `l2chroot: false` flag, which failed since `which` isn't a
      # dynamic executable). A skipped handler is not shown as changed/
      # failed and isn't counted in the recap, matching Ansible.
      if handler.when_condition
        begin
          when_result = evaluate_when_items(handler, vars_context, host)
        rescue ex : WhenEvaluationError
          # Flows through the normal handler result pipeline (#execute_
          # handler's own halt_if_failed/notify/display, or
          # execute_handler_loop's per-item aggregation for a looped
          # handler) exactly like the substitute_task_params rescue just
          # below - same shape when_error_result already builds for
          # execute_task_once, plus the [ERROR] chain real prints for it.
          return handler_when_error_result(ex, handler, host)
        end

        unless when_result
          connection_host = host.name
          item = vars_context["item"]?
          # A raw-truthy no_log that resolves false still censors the item
          # result, so its label is lost before real renders it (see
          # #skipped_loop_item_censored_label).
          shown = if item
                    skipped_loop_item_censored_label(handler, vars_context) ||
                      include_item_display_label(handler, item, vars_context, host)
                  end
          suffix = shown ? " => (item=#{shown}) " : ""
          unless Krikri::Oneline.enabled? && item
            # Module-keyed like a regular task's own skip line - a handler
            # include_tasks: reaches this site too (see #execute_handler_
            # plugin_once's own include dispatch below), and real prints its
            # full cleaned skip result at -v (issue #2894). The iteration
            # leaves its index_var binding in vars_context.
            index = handler.index_var.try { |name| vars_context[name]?.try(&.as_i?).try(&.to_i32) }
            puts Krikri::Oneline.skip_line(connection_host, "#{suffix}#{skipped_line_suffix_for(handler, host, handler.when_condition, item, handler.index_var, index, no_log: skipped_no_log?(handler, vars_context))}").colorize(:cyan)
          end
          return JSON.parse({
            "changed" => false,
            "failed"  => false,
            "skipped" => true,
          }.to_json)
        end
      end

      # ansible's PlayContext post-validation error is deferred until the
      # handler's when: passes (TaskExecutor._execute_internal), so a
      # when:-skipped handler never reports a broken connection keyword.
      # It still precedes the task's own post-validation/action
      # resolution below (issue #1419).
      begin
        check_task_connection_password(handler, host, vars_context, VarSubstitutor.new(vars: vars_context, host_name: host.name))
      rescue ex : ConnectionKeywordError
        return keyword_failure_json(ex, handler)
      end

      # include_tasks: on a handler (Anthony25.unbound's own "restart
      # unbound": `include_tasks: tasks/restart_unbound.yml`) -
      # Ansible lets a handler include a task file exactly like a regular
      # task can, splicing its tasks into the flush_handlers run. This
      # engine only special-cased include_tasks? on the regular-task path
      # (execute_task's own `return execute_include_tasks(task, host) if
      # task.include_tasks?` dispatch) - a handler fell all the way
      # through to the plugin-dispatch code below unconditionally, which
      # tried to upload/run a plugin binary for the synthetic "_include_
      # tasks" pseudo-module name and crashed the whole run outright
      # ("Plugin binary not found: _include_tasks") instead of running
      # the included file's tasks. Mirrors run_include_tasks_once's own
      # file-resolution + parse + run_task_list sequence (the same
      # method the regular-task path already delegates to), minus that
      # method's loop/vars: handling (round174-style handler loops are
      # already resolved one level up in #execute_handler_internal, and
      # a handler's own include_tasks: has no separate loop of its own
      # beyond the handler's).
      if handler.include_tasks?
        if result = include_keyword_failure(handler, host, vars_context)
          if register_name = handler.register
            register_result(host, register_name, result) unless register_name.empty?
          end
          return result
        end
        resolved_path, included_tasks, load_failed = load_handler_include_file(handler, host, vars_context)
        if load_failed
          # The missing-file / not-a-list fatal shape (and its failure
          # count + host halt) already happened inside the loader - see
          # its own comment. The marker only tells HandlerRunner's own
          # result-recording step to stand down.
          return JSON.parse({"changed" => false, "failed" => true, "handler_include_failure" => true}.to_json)
        end

        # Real's callback prints the include statement's own result line
        # as `included: <path> for <host>` right under the RUNNING
        # HANDLER banner - NOT the `ok: [host]` line an ordinary handler
        # result gets (live-verified vs 2.19.11; the flush still counts
        # the include as one `ok` in the PLAY RECAP). Same cyan shape the
        # regular-task include path prints (run_include_tasks_once).
        # Prints even for a comment-only (empty) file - real still shows
        # the included: line for one (live-verified vs 2.19.11).
        puts "included: #{resolved_path} for #{host.name}".colorize(:cyan)

        # Everything this file pulls in runs INSIDE the handler flush:
        # every banner under it - these tasks', nested include_tasks:'
        # and blocks' - is "RUNNING HANDLER [...]", not "TASK [...]"
        # (see @in_handler_flush's own comment). Restored so later
        # handlers in the same flush banner normally.
        previous_flush_banner = @in_handler_flush
        @in_handler_flush = true
        begin
          run_task_list(included_tasks, host)
        ensure
          @in_handler_flush = previous_flush_banner
        end

        # The `included:` line above IS the include statement's display -
        # already_displayed suppresses HandlerRunner's own result display
        # (an `ok: [host]` line real never prints here) while
        # update_stats still records the include's one `ok` in the recap,
        # exactly like the looped-handler path's marker.
        return JSON.parse({"changed" => false, "failed" => false, "already_displayed" => true}.to_json)
      end

      substitutor = VarSubstitutor.new(
        vars: vars_context,
        host_name: host.name
      )

      # Same keyword-first ordering as execute_task_once: become: comes
      # before become_user: (PlayContext's field order), so its error wins
      # and a task naming a fact in both prints the blocks in that order.
      # remote_user: renders ahead of both (see
      # TaskExecutor#render_task_remote_user).
      render_task_remote_user(handler, host, substitutor)
      if handler.become_expr
        begin
          resolve_task_become_flag(handler, host, vars_context, substitutor)
        rescue ex : UndefinedVariableError
          result = keyword_failure_json(ex, handler)
          if register_name = handler.register
            register_result(host, register_name, result) unless register_name.empty?
          end
          return result
        end
      end

      # Same keyword-first ordering as execute_task_once (Ansible templates
      # become_user before finalizing module args).
      substituted_become_user = begin
        resolve_task_become_user(handler, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        result = keyword_failure_json(ex, handler)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end
      substituted_become_flags = begin
        resolve_task_become_flags(handler, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        result = keyword_failure_json(ex, handler)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end
      substituted_become_method = begin
        resolve_task_become_method(handler, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        result = keyword_failure_json(ex, handler)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end

      # Issue #735: same diff:/check_mode: keyword post-validation as
      # execute_task_once/prepare_batch_step.
      if error = pre_environment_keyword_invalid_error(handler, host, vars_context)
        result = keyword_failure_json(error, handler)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end

      # Same no_log keyword-templating probe as execute_task_once (issue
      # #317): a notified handler whose templated no_log: references an
      # undefined variable fails like any other task instead of running
      # masked.
      if no_log_error = no_log_keyword_error(handler, vars_context)
        return no_log_keyword_failure_json(handler, no_log_error)
      end

      # Substitute variables in handler parameters. Same "finalization of
      # task args failed" rescue as execute_task_once/prepare_batch_step
      # (see there) - a handler has no equivalent before this, so a
      # strict: UndefinedVariableError would have crashed the whole run.
      # expand_templated_args for the same reason prepare_batch_step calls
      # it: a handler's args are finalized exactly like a task's, so real
      # emits its "unsafe template for task args" warning here too - it did
      # not, so a notified handler with `copy: "{{ d }}"` silently diverged
      # from Ansible's stderr.
      begin
        render_task_remote_user(handler, host, substitutor, late: true)
        substituted_env = substitute_task_environment(handler, substitutor)
        if error = post_environment_keyword_invalid_error(handler, host, vars_context)
          result = keyword_failure_json(error, handler)
          if register_name = handler.register
            register_result(host, register_name, result) unless register_name.empty?
          end
          return result
        end
        # Same ignore_errors: post-validation as execute_task_once (issue
        # #2471): the handler's keyword fails the handler before its module
        # runs instead of being read as a boolean.
        if error = ignore_errors_keyword_undefined_error(handler, vars_context)
          result = keyword_failure_json(error, handler)
          if register_name = handler.register
            register_result(host, register_name, result) unless register_name.empty?
          end
          return result
        end
        substituted_params = expand_templated_args(substitute_task_params(handler.params, substitutor, native_containers: handler.module_name.ends_with?("set_fact"), module_name: handler.module_name, task: handler), substitutor, handler)
      rescue ex
        # Real renders an undefined arg exactly as it does for a regular
        # task: the three-stanza [ERROR] chain under the RUNNING HANDLER
        # banner, ahead of the fatal line (live-verified vs ansible-core
        # 2.21.6, issue #2298). The handler path returned the result with
        # no chain at all, so only the fatal line showed. Printed inline
        # rather than stashed - a handler's result displays immediately
        # after this call, with no batch group to defer past - and
        # emit_finalization_error_block dedups a looped handler's repeats.
        if ex.is_a?(UndefinedVariableError)
          emit_finalization_error_block(handler, ex, host)
        end
        result = ex.is_a?(UndefinedVariableError) ? keyword_failure_json(ex, handler) : finalization_failure_json(ex, handler)
        # Not routed through apply_changed_failed_when - failed_when:/
        # changed_when: only reinterpret a MODULE result, and arg
        # finalization failed before any module ran (same reasoning as
        # execute_task_once's identical rescue). Ansible reports
        # `fatal:` here even with `failed_when: false` set.
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end

      if handler.module_name == "ansible.builtin.reboot"
        result = execute_reboot(substituted_params, exec_host, dispatch_vars, resolve_task_check_mode(handler, dispatch_vars), handler, substitutor, host, context_first: exec_host == host)
        result = apply_changed_failed_when(handler, result, vars_context, host)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end

      # Same role-relative src: resolution + remote staging a regular
      # task's #execute_task_once/#prepare_batch_step already do -
      # previously missing here entirely, so a handler using copy:/
      # template: with a role-relative src: (not just an action-plugin
      # module, see #execute_handler_internal's own doc comment above)
      # would fail identically to the resolve_role_relative_src bug just
      # fixed for regular tasks. Found while auditing that fix, not yet
      # hit by a real role in this round.
      substituted_params = resolve_role_relative_src(handler, substituted_params)
      copied = inline_copy_source_content(handler, substituted_params, exec_host, dispatch_vars, context_first: exec_host == host)
      if copied.is_a?(JSON::Any)
        result = apply_changed_failed_when(handler, copied, vars_context, host)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end
      substituted_params = copied
      # Ansible's unarchive/assemble action plugins crash on non-string
      # literal args at their own controller-side touch points, before
      # the src staging paths could leak the marker into a message or
      # upload path - see unarchive_assemble_literal_type_failure.
      if violation = unarchive_assemble_literal_type_failure(handler, substituted_params)
        result = apply_changed_failed_when(handler, violation, vars_context, host)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end
      staged = stage_controller_side_src(handler, substituted_params, exec_host, dispatch_vars, context_first: exec_host == host)
      if staged.is_a?(JSON::Any)
        result = apply_changed_failed_when(handler, staged, vars_context, host)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end
      substituted_params = staged

      # `timeout:` - same resolution and range validation the regular
      # task path runs (see execute_task_once), at the same point: after
      # arg finalization, BEFORE the action stage - real's alarm wraps
      # all of handler.run, action plugin included, and one deadline
      # started here covers the module dispatch below via its remainder.
      handler_timeout, timeout_failure = resolve_task_timeout(handler, substitutor)
      if timeout_failure
        return timeout_failure
      end
      handler_deadline = handler_timeout ? Time.instant + handler_timeout.seconds : nil

      # Real bug found benchmarking geerlingguy.jenkins: its own
      # "configure default users" handler is a template: task
      # (`handlers/main.yml`, not `tasks/`) - unlike #execute_task_once/
      # #prepare_batch_step above, this method never ran a handler's
      # module through ActionPluginManager at all, so template:'s own
      # controller-side render step (reading/rendering the .j2 file
      # locally, then injecting the result as a `content:` param before
      # dispatch) never happened for ANY handler, only regular tasks:.
      # The plugin then ran on the remote host with no `content:` param
      # at all and failed outright - not a silent divergence, every
      # template:/copy:-with-role-src:/etc. handler in a real playbook
      # would hit this identically.
      # The gather_facts action's own `parallel:` conversion runs inside the
      # action plugin, before any fact module - see
      # gather_facts_parallel_failure (executor_task_exec.cr).
      if violation = gather_facts_parallel_failure(handler, substituted_params, vars_context)
        result = apply_changed_failed_when(handler, violation, vars_context, host)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end

      # The gather_facts action's FACTS_MODULES resolution - see
      # gather_facts_modules_failure (executor_task_exec.cr).
      if violation = gather_facts_modules_failure(handler, substituted_params, vars_context)
        result = apply_changed_failed_when(handler, violation, vars_context, host)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end

      if ActionPluginManager.has_action_plugin?(handler.module_name) && !python_action_plugin_task?(handler)
        # real's action plugin reads play_context.become (synchronize
        # derives its remote rsync's --rsync-path from it), and real
        # resolves/validates the become: keyword before handler.run, so the
        # dispatch resolves it the same way the module path below does.
        action_become = begin
          resolve_task_become(handler, host, vars_context, substitutor)
        rescue ex : UndefinedVariableError
          return keyword_failure_json(ex, handler)
        end
        # `async:` on a handler's controller-side action is refused exactly
        # like a regular task's - real's post_validate resolves the keyword
        # before handler.run (issue #2790).
        handler_async = begin
          resolve_async_keyword(handler, substitutor)
        rescue ex : TaskKeywordError
          return keyword_failure_json(ex, handler)
        end
        # task_host is the TASK's own host, passed only when delegate_to: is
        # in play - same rule as the regular-task call sites in
        # executor_run_loop.cr (synchronize's dest_is_local branch must not
        # fire for a plain remote handler; see there for the round-2300304
        # detail).
        action_result = execute_action_with_deadline(handler_deadline) do
          ActionPluginManager.execute_action(
            handler.module_name,
            substituted_params,
            vars_context,
            exec_host,
            @inventory,
            handler.delegate_to ? host : nil,
            resolve_task_check_mode(handler, vars_context),
            handler_deadline,
            handler.action_name,
            task_source_file: handler.source_file,
            task_source_line: handler.source_line,
            task_raw_params: handler.params,
            become: action_become,
            become_user: substituted_become_user,
            diff_mode: resolve_task_diff_mode(handler, vars_context),
            async_seconds: handler_async
          )
        end
        # The deadline expired during the action stage itself - same
        # task-timeout failure the module-dispatch path returns.
        if action_result.nil?
          period = handler_timeout
          raise "handler timeout expiry without a period" unless period
          return task_timeout_result(period)
        end
        emit_assert_that_deprecations(handler, substituted_params, action_result, vars_context)

        unless action_result.success?
          failed = {
            "changed" => false,
            "failed"  => true,
            "msg"     => action_result.error_message || "Action plugin failed",
          } of String => Bool | String | Int32
          # An ACTION-level failure (a bare AnsibleActionFail raised by
          # the plugin itself) renders without the "Module failed." chain
          # segment - see ActionResult#action_level. Same key set the
          # run-loop's action-failure builders carry (live-verified
          # 2.19.11: a handler's template undefined failure prints real's
          # own two-link chain, nothing handler-special).
          if detail = action_result.error_detail?
            failed["_ansible_error_detail"] = detail
          end
          failed["_ansible_action_level"] = true if action_result.action_level?
          if err_origin = action_result.error_origin?
            failed["_ansible_error_origin"] = err_origin
            if origin_line = action_result.error_origin_line?
              failed["_ansible_error_origin_line"] = origin_line
            end
          end
          if cause = action_result.error_cause?
            failed["_ansible_error_cause"] = cause
          end
          if cause_origin = action_result.error_cause_origin?
            failed["_ansible_error_cause_origin"] = cause_origin
          end
          if undef_origin = undef_chain_result_origin(handler, action_result, host)
            failed["_ansible_undef_chain_origin"] = undef_origin
          end
          result_json = JSON.parse(failed.to_json)
          Krikri.mark_failed_key_order(result_json, FAILED_KEY_ORDER_MSG_FIRST)
          shape_debug_var_expression_failure(handler, result_json)
          return result_json
        end

        bump_hv_generation_for_add_host(handler.module_name)

        if final = action_result.final_result
          if timeout_with_console = action_plugin_timeout_result(final, handler_timeout)
            return timeout_with_console
          end
          result = apply_changed_failed_when(handler, final, vars_context, host)
          display_handler_module_skip(handler, host, vars_context, result)
          if register_name = handler.register
            register_result(host, register_name, result) unless register_name.empty?
          end
          return result
        end

        if modified_params = action_result.modified_params
          substituted_params = modified_params
        end
      end

      # Build config for plugin - serialized once, with
      # ansible_connection=local already in the wire payload when this
      # handler runs over SSH (same treatment as execute_task_once).
      #
      # A delegated handler's module runs under the DELEGATE's interpreter
      # vars in real ansible - that is how `delegate_to: localhost` picks up
      # the implicit localhost's own ansible_python_interpreter (issue
      # #1005) - while everything else keeps the notified host's context.
      wire_vars = vars_context
      if exec_host != host
        wire_vars = vars_context.dup
        INTERPRETER_VAR_KEYS.each do |key|
          if value = dispatch_vars[key]?
            wire_vars[key] = value
          end
        end
      end
      if PluginManager.remote_execution?(handler.module_name, exec_host, dispatch_vars, context_first: exec_host == host)
        wire_vars = dispatch_vars.dup
        wire_vars["ansible_connection"] = JSON::Any.new("local")
      end

      # Same interpreter-missing gate as execute_task_once's dispatch
      # site (see its comment there): real runs every module payload
      # under the handler's resolved interpreter before any module code
      # executes, so a path missing from the machine doing the work
      # fails the handler instead of running it.
      if failure = interpreter_missing_result(handler, host, exec_host, vars_context, substitutor)
        return apply_changed_failed_when(handler, failure, vars_context, host)
      end

      become = begin
        resolve_task_become(handler, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, handler)
      end

      config = build_plugin_config(handler, exec_host, substituted_params, wire_vars, substituted_become_user, substituted_env, become_flag: become, become_flags: substituted_become_flags, become_method: substituted_become_method)

      become_user = nil

      if become
        candidate = substituted_become_user
        become_user = (candidate.nil? || candidate.empty?) ? "root" : candidate

        unless PluginManager.valid_become_user?(become_user)
          return JSON.parse({
            "changed" => false,
            "failed"  => true,
            "msg"     => "become_user #{become_user.inspect} is not a valid username",
          }.to_json)
        end
      end

      # `timeout:` - the module dispatch inherits whatever of the task's
      # budget the action stage already spent (real's alarm is set once
      # around all of handler.run - see the resolution above).
      dispatch_timeout = remaining_dispatch_timeout(handler_deadline)

      # The arbitrary-Python-module runner, dispatched exactly where the
      # regular task path dispatches it (execute_task_once in
      # executor_run_loop.cr). Real resolves an unavailable name to the
      # playbook-adjacent collection tree's `plugins/modules/<name>.py` and
      # RUNS that file on the target; this handler path only knew the
      # source-LESS half of that guard (the skip above), so a collection
      # playbook's unqualified handler name - `import_playbook: ns.col.thing`
      # scopes a bare name to ns.col, issue #2816 - fell through to the
      # plugin dispatch with no binary and crashed the whole run with
      # "Plugin binary not found: <name>" (issue #2835).
      if handler.unavailable_module && (py_source = python_module_source_for(handler))
        result = execute_python_module(handler, File.read(py_source), substituted_params, exec_host, dispatch_vars, wire_vars, become, become_user, substituted_become_user, substituted_env, dispatch_timeout, substituted_become_flags, daemon_scope_for(host, exec_host), context_first: exec_host == host, become_method: substituted_become_method)
        if period = marker_task_timeout(result)
          return task_timeout_result(period)
        end
        # Same INJECT_INVOCATION shaping the task path applies (see there).
        result = InvocationInjection.strip(result) unless InvocationInjection.enabled?(vars_context)
        result = apply_changed_failed_when(handler, stamp_interpreter_discovery(handler, host, exec_host, vars_context, result), vars_context, host)
        if register_name = handler.register
          register_result(host, register_name, result) unless register_name.empty?
        end
        return result
      end

      result = PluginManager.execute_plugin(
        handler.module_name,
        config,
        exec_host,
        dispatch_vars,
        become,
        become_user,
        dispatch_timeout,
        substituted_become_flags,
        context_first: exec_host == host,
        become_method: substituted_become_method
      )

      if period = marker_task_timeout(result)
        return task_timeout_result(period)
      end
      # Same module-result marking the solo path does inside
      # execute_task_once - a failing script HANDLER renders the same
      # "Action failed:" header a failing script task does (real has one
      # action-plugin code path for both).
      result = shape_script_result(handler, result)

      # A handler's own changed_when:/failed_when:/register: were
      # entirely unapplied - this method just returned the raw plugin
      # result. Same "separate dispatch path from regular tasks, missing
      # a step the regular path already has" pattern already found for
      # handlers using an action-plugin module and handler loops (see
      # this method's own doc comment above, and execute_handler_loop's)
      # - found via geerlingguy.gitlab's own "restart gitlab" handler
      # (`command: gitlab-ctl reconfigure`, `failed_when:
      # gitlab_restart_handler_failed_when | bool`, `register:
      # gitlab_restart`): a real, expected-to-sometimes-fail reconfigure
      # (a known upstream GitLab/role-version incompatibility, not a
      # krikri-playbook bug - confirmed identically failing when run
      # directly on both hosts) always propagated as a genuine task
      # failure, since failed_when could never suppress it here, while
      # ansible-playbook's own run of the identical role reports
      # this handler as "changed", not failed.
      result = stamp_interpreter_discovery(handler, host, exec_host, vars_context, result)
      result = apply_changed_failed_when(handler, result, vars_context, host)
      display_handler_module_skip(handler, host, vars_context, result)

      if register_name = handler.register
        register_result(host, register_name, result) unless register_name.empty?
      end

      result
    end

    # The `skipping:` line for a handler whose MODULE skipped itself: check
    # mode reaching a module that refuses it (alexrmarques.nfs_server's
    # "Restart NFS CentOS" `command: exportfs -va` handler, issue #1399),
    # or a module/action plugin skipping itself (`debug:` below its
    # verbosity:). Unlike every other handler skip shape - a false when:,
    # an unavailable module, an empty/all-skipped loop - which all print
    # their own line before returning, these come straight back from the
    # action-plugin/module dispatch, so nothing displayed them at all
    # while HandlerRunner's skipped branch still booked the recap stat.
    # Real's callback renders it exactly like a regular task's skip line
    # (finish_single_task's skipped branch): bare at default verbosity, the
    # full module result dumped after it at -v, plus the item suffix inside
    # a looped handler.
    private def display_handler_module_skip(handler : Task, host : Host, vars_context : Hash(String, JSON::Any), result : JSON::Any) : Nil
      return unless result["skipped"]?.try(&.as_bool)
      return if Krikri.result_failed_flag(result)
      item = vars_context["item"]?
      # The oneline callback carries each item in its single aggregate
      # line instead of printing per-item lines (the non-looped shape
      # still prints).
      return if Krikri::Oneline.enabled? && item
      # Same label rules as this file's when:-false skip sites.
      shown = if item
                skipped_loop_item_censored_label(handler, vars_context) ||
                  include_item_display_label(handler, item, vars_context, host)
              end
      suffix = shown ? " => (item=#{shown}) " : ""
      # The per-item skip dump carries loop_control.index_var's pair too;
      # this path has no loop counter of its own, so read the binding the
      # iteration left in vars_context.
      index = handler.index_var.try do |name|
        vars_context[name]?.try(&.as_i?).try(&.to_i32)
      end
      puts Krikri::Oneline.skip_line(host.name, "#{suffix}#{Krikri::ResultDisplay.skip_result_suffix(result, item, handler.loop_var, handler.index_var, index, module_name: handler.module_name, no_log: resolve_task_no_log(handler, vars_context))}").colorize(:cyan)
    end
  end
end
