require "json"
require "colorize"
require "../host"
require "../playbook_parser"
require "../task_debugger"
require "./result_display"

module Krikri
  # HandlerRunner - Manages handler notification and execution
  # Handlers are notified during task execution and run at the end of the play
  class HandlerRunner
    property handlers : Array(Task)
    property hosts : Array(Host)

    # A last-moment check TaskExecutor runs for a handler that is about to
    # display and execute - free/host_pinned's BYPASS_HOST_LOOP refusal
    # (issue #1810) has to land before the RUNNING HANDLER banner, which
    # real never prints for the handler it aborts on. The proc itself is a
    # no-op outside free/host_pinned.
    property pre_execute_check : Proc(Task, Nil)? = nil

    # Track which handlers have been notified for each host
    @notified_handlers : Hash(String, Set(String))

    # True while #run's handler flush is executing - suppresses the
    # "Notification for handler ... has been saved." -vv line for
    # notifications raised by handlers themselves (Ansible only prints it
    # for regular-task results).
    @in_flush = false

    # Flush-time state used to attach notifications raised WHILE the
    # flush is running (a handler notifying another handler) to the
    # handler copy they execute on - see #attachments_for_notification.
    # Per host, the precomputed per-handler rendered names (empty for an
    # unusable handler - its name must never even be resolved, see
    # TaskExecutor#run_handlers).
    @flush_attachments : Hash(String, Set(Int32))? = nil
    @flush_rendered_names : Hash(String, Array(String))? = nil
    @flush_name_resolver : Proc(Task, Host, String)? = nil
    @flush_match_name_resolver : Proc(Task, Host, String)? = nil
    @flush_unusable_handlers : Set(Task)? = nil

    # Resolves a handler's (possibly templated, possibly inherited) no_log:
    # against the host's live vars.
    property no_log_resolver : Proc(Task, Host, Bool)? = nil

    # Whether the linear strategy runs this handler on the first notified
    # host only: a BYPASS_HOST_LOOP action (pause/add_host) or run_once:
    # (free/host_pinned keeps its warn-and-run-on-every-host behavior).
    property bypass_host_loop_elected : Proc(Task, Bool)? = nil

    # Called after the elected host ran a run_once handler, so the executor
    # can copy an explicit run_once: register: to the other hosts.
    property handler_run_once_completed : Proc(Task, Host, Nil)? = nil

    # Per-handler hooks the executor uses to collect handler include_tasks:
    # results across hosts and flush them grouped after every host of that
    # handler has loaded its file.
    property handler_scope_begin : Proc(Nil)? = nil
    property handler_scope_end : Proc(Nil)? = nil

    private def handler_no_log?(handler : Task, host : Host) : Bool
      (resolver = no_log_resolver) ? resolver.call(handler, host) : handler.no_log?
    end

    def initialize(@handlers : Array(Task), @hosts : Array(Host))
      @notified_handlers = Hash(String, Set(String)).new

      @hosts.each do |host|
        @notified_handlers[host.name] = Set(String).new
      end
    end

    # Notify a handler (by name or listen topic)
    # Handlers can be notified multiple times but only run once
    def notify(host : Host, handler_name : String) : Nil
      @notified_handlers[host.name].add(handler_name)
      # Ansible's strategy prints this (display.vv) per notification saved
      # from a REGULAR task's result - but not from within the handlers
      # phase itself, where the notification applies immediately instead.
      if !@in_flush && Krikri::RunOptions.verbosity >= 2
        puts "Notification for handler #{handler_name} has been saved."
      elsif @in_flush && (attachments = @flush_attachments) && (rendered_names = @flush_rendered_names) && (resolver = @flush_name_resolver)
        # A notification raised by a handler DURING the flush attaches
        # immediately to the copy it will run on (Ansible's strategy
        # processes notifications in the HANDLERS state the same way) -
        # without this, a handler notifying one still AHEAD in definition
        # order would never become eligible and its target would only
        # ever run through the backward-notification second pass.
        attachments[host.name].concat(
          attachments_for_notification(host, handler_name, rendered_names[host.name], @flush_match_name_resolver || resolver, @flush_unusable_handlers))
      end
    end

    # Check if any handlers were notified
    def any_notified? : Bool
      @notified_handlers.values.any?(&.size.> 0)
    end

    # Clears every host's notified-handler set, so a subsequent #run
    # call (from a later `meta: flush_handlers`, or the final end-of-
    # play flush) only picks up handlers notified SINCE the last flush,
    # not ones already run. Ansible's own flush_handlers has this
    # same "only runs what's still pending" semantics - a handler
    # already flushed once doesn't run a second time just because the
    # end-of-play flush also fires.
    def clear_notified! : Nil
      @hosts.each { |host| @notified_handlers[host.name].clear }
    end

    # Run all notified handlers
    # Handlers run in the order they are defined, not the order they were notified
    # This matches Ansible behavior
    #
    # *name_resolver* renders a handler's own `name:` against its real
    # vars_context (mirrors TaskExecutor#render_task_name_for_display -
    # HandlerRunner has no vars_context machinery of its own, so this is
    # threaded in the same way *execute_callback* already is). Needed
    # because a role-loaded handler's name is frequently itself a
    # template (`prometheus.prometheus`'s own `_common` role:
    # `name: "Restart {{ _common_service_name }}"`) - matching against
    # the raw, unrendered `handler.name` (as this used to) never equals
    # any real notify: string.
    # *ignore_errors_resolver* resolves a handler's (possibly templated)
    # `ignore_errors:` against its real scope, threaded the same way
    # (mirrors TaskExecutor#resolve_task_ignore_errors): a failing
    # handler caught by it must print "...ignoring" and count ok +
    # ignored in the recap, never failed (issue #1112) - the same
    # resolution execute_handler_internal's own halt decision uses, so
    # display, stats and halting can never disagree.
    # *delegate_resolver* renders a handler's `delegate_to:` for the
    # result line's `host -> delegate` label (ansible's
    # CallbackBase.host_label reads the task keyword for handlers too -
    # live-verified, issue #1245); HandlerRunner has no variable context
    # of its own to resolve it against.
    # *skip_host* answers whether a host takes part in this flush at all: a
    # prior task failed on it (unrescued, no ignore_errors:) or the
    # connection was lost, and - since it is asked before every handler -
    # also whether a handler failed for it earlier in this same flush.
    # Once a host is out, it's out entirely, handlers included - and
    # --force-handlers only rescues the FAILED half (it lifts the halt,
    # never the unreachability: without the unreachable hosts in this
    # check an unreachable host's handler dialled the dead endpoint again
    # and booked a second unreachable in the recap, issue #1704).
    # Previously unfiltered: @hosts.each below ran unconditionally, so
    # a host whose LAST regular task failed (round 83's
    # robertdebock.keepalived: "Start keepalived" times out and halts
    # the host) still ran its own previously-notified "Restart
    # keepalived" handler at the implicit end-of-play flush, since
    # that flush happens after halt_if_failed already halted the host
    # but before this method had any way to know. Ansible shows
    # exactly one failure (the halting task); krikri-playbook showed
    # two (the halting task, then the handler that should never have
    # run).
    # *match_name_resolver* renders a handler's name for NOTIFICATION
    # MATCHING only (play-level vars, #3501): ansible's search renders
    # each handler name once with get_vars(play=, task=) - no host
    # scope - while the displayed banner is rendered per host. Without
    # a resolver (unit tests) the raw name is the match name.
    def run(
      execute_callback : Proc(Task, Host, JSON::Any),
      results : Hash(String, Hash(String, Int32)),
      diff_mode : Bool,
      name_resolver : Proc(Task, Host, String)? = nil,
      skip_host : Proc(String, Bool)? = nil,
      unusable_handlers : Set(Task)? = nil,
      ignore_errors_resolver : Proc(Task, Host, Bool)? = nil,
      delegate_resolver : Proc(Task, Host, String?)? = nil,
      debugger : String? = nil,
      debug_strategy : Bool = false,
      match_name_resolver : Proc(Task, Host, String)? = nil,
    )
      return unless any_notified?

      bannered = Set(Int32).new
      @in_flush = true

      # Attach every pending notification to the handler COPY it will
      # actually run on, resolved the way Ansible resolves notifications
      # at flush time (search_handlers_by_notification): execution is
      # still forward definition order, but a notification attaches to
      # the LAST handler matching its name ("last handler loaded with
      # the same name wins"), and, via the separate listen: loop, to the
      # last definition of each distinct handler name whose listen:
      # covers it. Matching the FIRST copy instead made the wrong copy
      # run whenever a role's handlers exist twice - loaded statically
      # as a dependency AND again through a later include_role: (issue
      # #804, 0x0i.geth: the dependency copy of "Reload systemd units"
      # sits before geth's own "Restart Geth service" in the handler
      # list while the include_role copy lands after it, so matching the
      # first copy ran "Reload systemd units" before "Restart Geth
      # service" where ansible ran them the other way around).
      attachments = Hash(String, Set(Int32)).new
      rendered_names = Hash(String, Array(String)).new
      @hosts.each do |host|
        targets = Set(Int32).new
        per_host_names = @handlers.map do |handler|
          if unusable_handlers.try(&.includes?(handler))
            ""
          else
            match_name_resolver.try(&.call(handler, host)) || name_resolver.try(&.call(handler, host)) || handler.name
          end
        end
        rendered_names[host.name] = per_host_names
        @notified_handlers[host.name].each do |notification|
          targets.concat(attachments_for_notification(host, notification, per_host_names, match_name_resolver || name_resolver, unusable_handlers))
        end
        attachments[host.name] = targets
      end
      @flush_attachments = attachments
      @flush_rendered_names = rendered_names
      @flush_name_resolver = name_resolver
      @flush_match_name_resolver = match_name_resolver
      @flush_unusable_handlers = unusable_handlers

      # A handler runs at most once per host, no matter how many times
      # it was notified - and, since include_role: (possibly looped) can
      # dynamically add further Task objects that happen to share a name
      # with an existing handler (e.g. the same role included twice),
      # no matter how many distinct Task objects share that name either.
      already_ran = Hash(String, Set(String)).new
      @hosts.each { |host| already_ran[host.name] = Set(String).new }

      # Handlers run in definition order. A handler notified by another
      # handler that sits EARLIER in that order has already been passed
      # by the time the notification lands, so Ansible makes ONE
      # further pass for those - and exactly one: notifications raised
      # during that second pass are dropped when the flush ends.
      # Verified against ansible-core 2.19.4: a handler notifying an
      # earlier one runs "H2 H1"; a self-notifying handler runs exactly
      # TWICE; a backward chain C->B->A runs "C B" and never reaches A.
      # Handlers that must run again in the second pass, by index: a
      # handler is only eligible if it was notified AFTER it had already
      # been reached in pass one. Keying on the index rather than the
      # name keeps a duplicated handler name to the single copy pass one
      # resolves. A notification for a handler still AHEAD in definition
      # order is picked up by pass one itself and must not run twice
      # ("first" notifying "second" runs H1 H2, not H1 H2 H2).
      second_pass = Hash(String, Set(Int32)).new
      @hosts.each { |host| second_pass[host.name] = Set(Int32).new }

      2.times do |pass|
        @handlers.each_with_index do |handler, handler_index|
          unusable = unusable_handlers.try(&.includes?(handler)) || false
          handler_scope_begin.try &.call
          begin
            elected_host = elected_handler_host(handler, handler_index, pass, name_resolver,
              skip_host, attachments, already_ran, second_pass, unusable)
            @hosts.each do |host|
              next if elected_host && host.name != elected_host.name
              run_handler_on_host(handler, handler_index, host, pass,
                execute_callback, results, diff_mode, name_resolver, skip_host,
                ignore_errors_resolver, delegate_resolver, attachments[host.name],
                already_ran[host.name], second_pass[host.name], bannered,
                debugger, debug_strategy, unusable)
            end
            if elected_host && (completed = handler_run_once_completed)
              completed.call(handler, elected_host)
            end
          ensure
            handler_scope_end.try &.call
          end
        end

        # Anything notified during the SECOND pass is discarded, matching
        # Ansible - so the loop is bounded at two passes regardless
        # of how handlers notify each other.
        break if pass == 1
      end

      @in_flush = false
      @flush_attachments = nil
      @flush_rendered_names = nil
      @flush_name_resolver = nil
      @flush_unusable_handlers = nil
      clear_notified!
    end

    # The host a run_once/BYPASS_HOST_LOOP handler runs on (the first one
    # that would execute it), or nil when this handler is not host-loop
    # bypassing or no host is eligible.
    private def elected_handler_host(handler : Task, handler_index : Int32, pass : Int32,
                                     name_resolver : Proc(Task, Host, String)?,
                                     skip_host : Proc(String, Bool)?,
                                     attachments : Hash(String, Set(Int32)),
                                     already_ran : Hash(String, Set(String)),
                                     second_pass : Hash(String, Set(Int32)),
                                     unusable : Bool) : Host?
      pred = bypass_host_loop_elected
      return nil unless pred && pred.call(handler)
      @hosts.find do |host|
        handler_eligible?(handler, handler_index, host, pass, name_resolver,
          skip_host, attachments[host.name], already_ran[host.name],
          second_pass[host.name], unusable)
      end
    end

    # Whether *handler* would run on *host* for *pass*, without mutating the
    # already-ran state - used by the run_once/bypass-host-loop election to
    # pick the first host that will really execute it.
    private def handler_eligible?(handler : Task, handler_index : Int32, host : Host,
                                  pass : Int32,
                                  name_resolver : Proc(Task, Host, String)?,
                                  skip_host : Proc(String, Bool)?,
                                  attached : Set(Int32),
                                  already_ran : Set(String),
                                  second_pass : Set(Int32),
                                  unusable : Bool) : Bool
      return false if skip_host.try(&.call(host.name))
      ran_key = unusable ? "\u0000#{handler.name}" : (name_resolver.try(&.call(handler, host)) || handler.name)
      eligible_this_pass?(pass, handler_index, ran_key, attached, already_ran, second_pass)
    end

    # Runs *handler* on *host* for *pass* if eligible; returns true when
    # the handler actually triggered (for the blank-line display after a
    # handler that ran on at least one host).
    private def run_handler_on_host(handler : Task, handler_index : Int32, host : Host,
                                    pass : Int32,
                                    execute_callback : Proc(Task, Host, JSON::Any),
                                    results : Hash(String, Hash(String, Int32)),
                                    diff_mode : Bool,
                                    name_resolver : Proc(Task, Host, String)?,
                                    skip_host : Proc(String, Bool)?,
                                    ignore_errors_resolver : Proc(Task, Host, Bool)?,
                                    delegate_resolver : Proc(Task, Host, String?)?,
                                    attached : Set(Int32),
                                    already_ran : Set(String),
                                    second_pass : Set(Int32),
                                    bannered : Set(Int32),
                                    debugger : String? = nil,
                                    debug_strategy : Bool = false,
                                    unusable : Bool = false) : Bool
      return false if skip_host.try(&.call(host.name))

      # A handler whose name does not template runs only when a notification
      # attached it by its listen: topic (attachments_for_notification never
      # matches it by name). Its banner is the error marker, which the name
      # resolver renders, so that render waits for eligibility; its
      # already-ran key is the RAW name, since two failing names can banner
      # identically while real runs both.
      ran_key = unusable ? "\u0000#{handler.name}" : (name_resolver.try(&.call(handler, host)) || handler.name)
      return false unless eligible_this_pass?(pass, handler_index, ran_key,
                            attached, already_ran, second_pass)
      already_ran.add(ran_key)
      rendered_name = unusable ? (name_resolver.try(&.call(handler, host)) || handler.name) : ran_key

      # ansible reaches VariableManager.get_vars for a handler only when
      # a flush actually runs it, so its parse-time reserved-name warning
      # prints here (issue #473) - once per Task object, never for a
      # handler nothing notified.
      if text = handler.pending_reserved_warning
        handler.pending_reserved_warning = nil
        STDERR.print text
      end

      # Display-only role prefix (verified live against
      # ansible-core 2.19.12: "RUNNING HANDLER [myrole : my
      # handler]") - reads handler.role_name directly rather
      # than folding into rendered_name, which
      # should_run_handler?/eligible_this_pass? also use for
      # notify: MATCHING; prefixing that shared value would
      # make a plain `notify: my handler` stop matching a
      # role handler's own bare notified name.
      role_prefix = (rn = handler.role_name) ? "#{rn} : " : ""
      pre_execute_check.try &.call(handler)
      print_handler_display(handler, handler_index, rendered_name, host, bannered, role_prefix)

      # Execute handler using the callback
      result = execute_callback.call(handler, host)

      # Anything this handler notified that sits at or BEFORE its
      # own position has already been passed, so it needs the
      # second pass. Collected during pass one only -
      # Ansible drops notifications raised during the second.
      if pass == 0 && (result["changed"]?.try(&.as_bool?) == true)
        # Read from the handler's OWN notify: list rather than
        # diffing @notified_handlers - that is a Set, so a
        # handler re-notifying something already notified (most
        # obviously itself) changes nothing there and the
        # re-notification would be invisible.
        handler.notify.try &.each do |raised|
          # Resolved exactly like a notification from a regular task
          # (#attachments_for_notification): rendered names, block order,
          # and listen: TOPICS all take part, so a handler notifying an
          # earlier one by a topic that handler listens on still fires the
          # second pass, and a duplicated name resolves to the ONE copy
          # pass one would have run.
          attachments_for_notification(host, raised, flushed_rendered_names(host, name_resolver),
            name_resolver, @flush_unusable_handlers).each do |index|
            second_pass.add(index) if index <= handler_index
          end
        end
      end

      # A skipped handler already printed its own "skipping: [host]"
      # line inside the executor - a false when: and the other
      # pre-dispatch skips in execute_handler_plugin_attempt, a
      # module-side (check mode / plugin-voluntary) skip at the end of
      # that same method. ResultDisplay#display_result has no notion
      # of "skipped" at all - it would otherwise print a second,
      # contradictory "ok:" line right underneath, and
      # #update_stats would count it toward "ok" instead of
      # "skipped" in the recap.
      record_handler_result(result, results[host.name], host, handler, diff_mode,
        handler_result_ignore_errors(handler, result, host, ignore_errors_resolver),
        delegate_resolver.try(&.call(handler, host)))

      run_handler_debugger(handler, host, rendered_name, result, execute_callback,
        diff_mode, debugger, debug_strategy)

      true
    end

    # Ansible's task debugger lives in the strategy, not the task path, so
    # a failing HANDLER prompts exactly like a failing task - with the
    # "HANDLER: " label Handler's own repr gives it, and only after the
    # fatal line is displayed (the debugger closure wraps the result
    # processing). Live-verified against ansible-core 2.21.6: a handler
    # failing under `strategy: debug` prints its fatal line, then
    # `[host] HANDLER: <name> (debug)> `, and the debugger's EOF quit
    # ("User interrupted execution") ends the run at exit 99 with no
    # PLAY RECAP - which is what a non-interactive run of a play using
    # this strategy always sees.
    private def run_handler_debugger(handler : Task, host : Host, rendered_name : String,
                                     result : JSON::Any,
                                     execute_callback : Proc(Task, Host, JSON::Any),
                                     diff_mode : Bool, debugger : String?,
                                     debug_strategy : Bool) : Nil
      setting = handler.debugger || debugger
      # TASK_DEBUGGER_IGNORE_ERRORS defaults true: a handler whose own
      # ignore_errors: caught the failure never opens the prompt.
      global = setting.nil? && debug_strategy && !handler.ignore_errors_kw.value?
      return unless global ? TaskDebugger.globally_triggered?(result) : TaskDebugger.triggered?(setting, result)

      current = result
      loop do
        case TaskDebugger.run(rendered_name, host.name, current,
          Hash(String, JSON::Any).new, handler, nil, kind: "HANDLER")
        in TaskDebugger::Outcome::Continue
          return
        in TaskDebugger::Outcome::Redo
          current = execute_callback.call(handler, host)
          ResultDisplay.display_result(host, current, diff_mode, ignore_errors: handler.ignore_errors_kw.value?,
            no_log: handler_no_log?(handler, host), module_name: handler.module_name, source_task: handler)
          triggered = global ? TaskDebugger.globally_triggered?(current) : TaskDebugger.triggered?(setting, current)
          return unless triggered
        end
      end
    end

    # The -vv/console display block for one handler run: Ansible's default
    # callback prints one "NOTIFIED HANDLER <name> for <host>" line per
    # host the handler was newly notified on, then the RUNNING HANDLER
    # banner (once per handler), then the same `task path:` line a
    # regular task gets under its banner.
    private def print_handler_display(handler : Task, handler_index : Int32,
                                      rendered_name : String, host : Host,
                                      bannered : Set(Int32), role_prefix : String) : Nil
      if Krikri::RunOptions.verbosity >= 2 && !Krikri::Oneline.enabled?
        puts "NOTIFIED HANDLER #{rendered_name} for #{host.name}"
      end
      unless bannered.includes?(handler_index)
        Krikri::OutputBanner.banner("RUNNING HANDLER [#{role_prefix}#{rendered_name}]")
        # Same per-task timestamp-line treatment as regular tasks (the
        # handler shows up in the TASKS RECAP under its own name,
        # live-verified) - recorded once per handler, where the banner is.
        Krikri::ProfileTasks.record_task_start(handler, rendered_name)
        bannered << handler_index
      end
      if Krikri::RunOptions.verbosity >= 2 && !Krikri::Oneline.enabled? && (file = handler.source_file) && handler.source_line > 0
        puts "task path: #{File.expand_path(file)}:#{handler.source_line}"
      end
    end

    # Whether *handler* runs for *host* on this pass. Pass one is the
    # ordinary definition-order sweep, restricted to the handler copies
    # the pending notifications actually attach to (see
    # #attachments_for_notification); pass two runs only the handler
    # copies a handler re-notified from BEHIND it, regardless of having
    # already run - which is how a self-notifying handler ends up
    # running twice. Pass two keys on the copy's index, not its name, so
    # a duplicated name still runs only the one copy.
    private def eligible_this_pass?(pass : Int32, handler_index : Int32,
                                    rendered_name : String,
                                    attached : Set(Int32),
                                    already_ran : Set(String),
                                    second_pass : Set(Int32)) : Bool
      return second_pass.includes?(handler_index) unless pass == 0

      !already_ran.includes?(rendered_name) && attached.includes?(handler_index)
    end

    # A failing handler caught by ignore_errors: must print its
    # "...ignoring" and count ok + ignored, never failed, in the recap
    # exactly like a regular task's ignored failure (issue #1112).
    # Resolved through the threaded resolver against the handler's real
    # scope - the same resolution execute_handler_internal's halt
    # decision already uses - so a templated `ignore_errors: "{{
    # ansible_check_mode }}"` follows the live value, not the parse-time
    # guess; without a resolver the guess stands.
    #
    # A failure raised before the handler's keywords were post-validated
    # (a raising when:) - or BY that post-validation (issue #2471) - only
    # honours a literal boolean, exactly like a regular task's - see
    # Task#ignore_errors_before_keyword_templating?.
    private def handler_result_ignore_errors(handler : Task, result : JSON::Any, host : Host,
                                             ignore_errors_resolver : Proc(Task, Host, Bool)?) : Bool
      return handler.ignore_errors_before_keyword_templating? if Krikri.unresolved_ignore_errors_result?(result)
      if resolver = ignore_errors_resolver
        resolver.call(handler, host)
      else
        handler.ignore_errors_kw.value?
      end
    end

    # Records one handler result: a when:-skipped handler, a looped
    # handler that already printed its own per-item lines, or an
    # ordinary one that still needs displaying.
    private def record_handler_result(result : JSON::Any, stats : Hash(String, Int32),
                                      host : Host, handler : Task, diff_mode : Bool,
                                      ignore_errors : Bool,
                                      delegate_target : String? = nil) : Nil
      if result["meta_handler"]?.try(&.as_bool)
        # A meta: handler produced no result line and takes no recap
        # bucket in real (its only output is the banner and, at -vv, the
        # META: line) - nothing to display or count (issue #2633).
        return
      end
      if result["handler_unreachable_counted"]?.try(&.as_bool)
        # The unreachable was already booked (fatal report, unreachable
        # stat, host halted) inside TaskExecutor#execute_handler_internal -
        # this step must neither display a second line nor recount it.
        return
      end
      if result["handler_include_failure"]?.try(&.as_bool) || result["handler_include_counted"]?.try(&.as_bool)
        # A handler include_tasks: whose file is missing already printed
        # its own fatal shape AND counted the failure (and halted the
        # host) inside TaskExecutor#fail_include_tasks_file_not_found -
        # this step must neither display a second line nor recount it.
        # handler_include_counted is the looped include's twin: every
        # iteration's ok/skip/failure was booked inside
        # #execute_handler_include_loop itself.
        return
      end
      if result["skipped"]?.try(&.as_bool)
        stats["skipped"] = (stats["skipped"]? || 0) + 1
      elsif result["already_displayed"]?.try(&.as_bool)
        # A looped handler (execute_handler_loop) already printed
        # its own per-item result lines - only the stats (from
        # its changed:/failed: aggregate across every item) still
        # need recording here, not a second summary display line.
        ResultDisplay.update_stats(stats, result, ignore_errors)
      else
        # no_log: a handler is as capable of holding a secret as
        # any other task, and this is the non-looped handler's
        # own display path - the looped one goes through
        # execute_handler_loop, which passes it too.
        ResultDisplay.display_result(host, result, diff_mode, ignore_errors: ignore_errors, no_log: handler_no_log?(handler, host), module_name: handler.module_name, delegate_target: delegate_target, source_task: handler)
        ResultDisplay.update_stats(stats, result, ignore_errors)
      end
    end

    # Which handler indices (copies) a single notification attaches to,
    # mirroring Ansible's search_handlers_by_notification. Ansible walks
    # the play's handler BLOCKS in reverse (a later block's copy wins
    # over an earlier block's) but each block FORWARD, so among
    # same-named copies inside ONE block the first definition is the one
    # that runs, while a later block's copy still beats an earlier
    # block's. Flattening that into a single global reverse sweep made
    # the last definition win everywhere: issue #804 needed the
    # include_role copy to win over the statically-loaded dependency copy
    # (separate blocks), but issue #1254 hit the other half, where the
    # block-local copy ansible ran was the FIRST same-named definition.
    # The name pass stops at the first match, and the listen pass then
    # attaches every handler whose listen: covers the notification in the
    # same order, deduped by handler name so that among same-named copies
    # only that block-order-first one is notified.
    private def attachments_for_notification(host : Host, notification : String,
                                             rendered_names : Array(String),
                                             name_resolver : Proc(Task, Host, String)?,
                                             unusable_handlers : Set(Task)?) : Array(Int32)
      targets = [] of Int32

      # Rendered names are precomputed per flush for the handlers known
      # then; a handler appended DURING the flush (a handler's own
      # include_role:) sits beyond the array and is rendered on demand
      # here.
      rendered_at = ->(index : Int32) : String {
        if index < rendered_names.size
          rendered_names[index]
        else
          handler = @handlers[index]
          if unusable_handlers.try(&.includes?(handler))
            ""
          else
            name_resolver.try(&.call(handler, host)) || handler.name
          end
        end
      }

      ordered_indices = handler_indices_in_block_order

      ordered_indices.each do |index|
        handler = @handlers[index]
        next if unusable_handlers.try(&.includes?(handler))
        if name_matches_notification?(handler, rendered_at.call(index), notification)
          targets << index
          break
        end
      end

      # The listen pass takes a handler whose name does not template too
      # (real searches it by its listen: topics alone), deduped by the
      # name the handler is known by: its rendered name, or the raw
      # template when that failed.
      seen_names = Set(String).new
      ordered_indices.each do |index|
        handler = @handlers[index]
        next unless (handler.listen || [] of String).includes?(notification)
        key = unusable_handlers.try(&.includes?(handler)) ? handler.name : rendered_at.call(index)
        next if !key.empty? && seen_names.includes?(key)
        seen_names << key
        targets << index
      end

      targets
    end

    private def flushed_rendered_names(host : Host, name_resolver : Proc(Task, Host, String)?) : Array(String)
      @flush_rendered_names.try(&.[host.name]?) || @handlers.map do |candidate|
        (@flush_match_name_resolver || name_resolver).try(&.call(candidate, host)) || candidate.name
      end
    end

    # Handler indices in Ansible's resolution order: blocks from last to
    # first, each block's own handlers in definition order. Handlers a
    # dynamic include_role: appends mid-run carry a block id beyond the
    # play's static ones (see Task#handler_block_id), so they keep
    # winning over everything loaded before them.
    private def handler_indices_in_block_order : Array(Int32)
      by_block = Hash(Int32, Array(Int32)).new
      @handlers.each_with_index do |handler, index|
        (by_block[handler.handler_block_id] ||= [] of Int32) << index
      end
      by_block.keys.sort!.reverse!.flat_map { |block_id| by_block[block_id] }
    end

    # The one name-attachment predicate, shared with the notify-time
    # existence check (TaskExecutor#handler_answers_to?): a notification
    # answers to a handler only as an exact match against its rendered
    # bare name or its role-qualified "role : name" label, mirroring
    # ansible's search_handlers_by_notification set
    # {handler.name, get_name(include_role_fqcn=False),
    #  get_name(include_role_fqcn=True)} (#3501, live vs 2.21.6: a
    # wrong qualifier matches nothing, not even a handler whose bare
    # name follows it, and a bare notify never matches a handler
    # literally named "role : name").
    def self.name_matches_notification?(handler : Task, rendered_name : String, notification : String) : Bool
      return true if notification == rendered_name
      return false unless role_name = handler.role_name
      return true if notification == "#{role_name} : #{rendered_name}"

      # A collection role answers to its short name too:
      # get_name(include_role_fqcn=False) drops the collection.
      collection = handler.ansible_collection_name
      return false unless collection && role_name.starts_with?("#{collection}.")
      notification == "#{role_name[(collection.size + 1)..]} : #{rendered_name}"
    end

    private def name_matches_notification?(handler : Task, rendered_name : String, notification : String) : Bool
      self.class.name_matches_notification?(handler, rendered_name, notification)
    end
  end
end
