require "./executor"
require "../keyword_message"
require "../controller_python"
require "../python_filter_runner"
require "../plugin_helpers/ansible_splitlines"
require "../plugin_helpers/module_crash_wording"
require "../plugin_helpers/script_pty_capture"
require "../module_utils_deprecations"
require "../connection_types"
require "../shell_type_setting"
require "../interpreter_not_found"
require "../unknown_error_refill"
require "../template_syntax_error_text"

module Krikri
  class TaskExecutor
    private def run_free_for_host(tasks : Array(Task), host : Host) : Nil
      tasks.each do |task|
        break if @halted_hosts.includes?(host.name)
        # Real aborts the whole run at the first host that dequeues a
        # BYPASS_HOST_LOOP task (see #check_free_strategy_bypass_host_loop!),
        # so the other hosts must not keep racing through the rest of the
        # play while this one unwinds.
        break if @bypass_host_loop_fatal

        warn_free_strategy_run_once(task)

        buffer = IO::Memory.new
        OutputRouting.redirect_current_fiber_to(buffer)
        begin
          run_task_list([task], host)
        ensure
          OutputRouting.clear_current_fiber_redirect
          print buffer.to_s
        end
      end
    end

    private def free_strategy? : Bool
      strategy = @strategy
      return false unless strategy
      strategy == "free" || strategy == "host_pinned"
    end

    # Real's free strategy - and host_pinned, which subclasses it - does
    # not honor run_once: at all: it warns and runs the task for EVERY host
    # in the inventory list, each host registering its own result
    # (free.py:167-173, live-verified vs ansible-core 2.21.6, issue #2459).
    # Display dedupes the identical text, so three run_once tasks in one
    # play still print this once; emitting it per host lands it in the same
    # place real does, ahead of the first task's banner.
    private def warn_free_strategy_run_once(task : Task) : Nil
      return unless free_strategy?
      return unless task.run_once?
      ResultDisplay.emit_display_warning(
        "Using run_once with the free strategy is not currently supported. " \
        "This task will still be executed for every host in the inventory list.")
    end

    # `strategy: debug` (or ANSIBLE_STRATEGY=debug) runs linearly but with
    # ansible's task debugger globally enabled - see
    # TaskDebugger.globally_triggered? and #debug_if_requested.
    private def debug_strategy? : Bool
      @strategy == "debug"
    end

    # `strategy: free` - each host runs a section's task list on its own,
    # with no barrier between tasks, so a fast host races ahead while a
    # slow one is still on an earlier task. Verified against ansible-core
    # 2.21.6: with h1 sleeping in task 1, h2 prints its own banner and
    # result for BOTH tasks before h1 reports task 1 at all.
    #
    # Bounded by --forks, like every other fan-out here. Output is NOT
    # buffered per host: Ansible interleaves these lines as they
    # happen, which is the whole visible point of the strategy.
    private def run_free(tasks : Array(Task)) : Nil
      hosts = @hosts
      return if hosts.empty?

      if hosts.size == 1 || @forks <= 1
        hosts.each { |host| run_free_for_host(tasks, host) }
        return
      end

      gate = Channel(Nil).new(Math.min(hosts.size, @forks))
      Math.min(hosts.size, @forks).times { gate.send(nil) }
      done = Channel(Nil).new(hosts.size)

      hosts.each do |host|
        spawn do
          gate.receive
          begin
            run_free_for_host(tasks, host)
          rescue ex : BypassHostLoopFatalError
            # A worker fiber's uncaught exception is only reported at exit,
            # which would leave the rest of the play running - real kills
            # the whole run here, so hand it back to the main fiber.
            @bypass_host_loop_fatal = ex
          ensure
            gate.send(nil)
            done.send(nil)
          end
        end
      end

      hosts.size.times { done.receive }
      if fatal = @bypass_host_loop_fatal
        raise fatal
      end
    end

    # Whether *task* can safely fan out across hosts via --forks. Excluded:
    # run_once: (needs @hosts.first to have actually finished before other
    # hosts can copy its register via copy_run_once_register - a real
    # ordering dependency, not just a data-race concern), block?/
    # include_role? (recurse into their own nested task lists and
    # ensure_grouped calls via run_task_batch - kept serial to sidestep any
    # question of concurrent re-entrancy into the batching planner), and
    # include_tasks? (both the plain and the looped shape are handled by
    # their own multi-host paths in run_task_batch, before this is ever
    # consulted - they have to run include-by-include across hosts, not as
    # one host's whole subtree).
    private def task_forkable?(task : Task) : Bool
      # A BYPASS_HOST_LOOP action (pause, add_host) joins run_once: here:
      # real queues it for the FIRST host only, so there is no per-host
      # work left to fan out and keeping it serial keeps the display in
      # inventory order (issue #2657).
      return false if bypass_host_loop_elected?(task)
      return false if task.block?
      return false if task.include_tasks?
      return false if task.include_role?
      # A meta: task does no remote work, so a worker fiber buys nothing -
      # and it must not need one: a raising when: on a meta: aborts the
      # whole run (see meta_when_fatal), an exception only the main fiber
      # can deliver to krikri-playbook's own rescue. A worker's uncaught
      # exception is merely reported at exit, leaving the rest of the play
      # to run.
      return false if task.meta?
      true
    end

    # --step gate: asks before each task; "c" continues without asking for
    # the rest of the run, and a closed stdin (EOF) declines.
    private def step_allows?(task : Task) : Bool
      return true unless CliOptions.step?
      return true if @step_continue

      print "Perform task: TASK: #{task.name} (N)o/(y)es/(c)ontinue: "
      answer = (STDIN.gets || "").strip.downcase

      case answer
      when "c"
        @step_continue = true
        true
      when "y"
        true
      else
        false
      end
    end

    # True once this play should stop for EVERY host. Also records the
    # decision so krikri-playbook.cr can skip the remaining serial: batches
    # - Ansible does not start the next batch after an abort
    # (verified: `serial: 1` + any_errors_fatal with h2 failing runs h1's
    # batch fully, then stops; h3 never runs at all).
    getter? play_aborted : Bool = false

    private def abort_play?(hosts : Array(Host)) : Bool
      return true if @play_aborted
      return false if hosts.empty?

      failed = hosts.count { |host| @halted_hosts.includes?(host.name) }
      return false if failed == 0

      threshold_crossed = false
      triggered =
        if @any_errors_fatal
          true
        elsif limit = @max_fail_percentage
          # Strictly greater, matching Ansible. Ansible measures
          # _tqm._failed_hosts here, which never books a failure that
          # left a rescue:/always: chain running (see
          # @chain_pending_failures) - so those hosts don't count.
          # An unreachable host is booked in _tqm._unreachable_hosts
          # instead, so it never counts either: a dead host in the fleet
          # must not abort the play for the healthy ones still running.
          counted = hosts.count do |host|
            @halted_hosts.includes?(host.name) &&
              !@chain_pending_failures.includes?(host.name) &&
              !@unreachable_hosts.includes?(host.name)
          end
          threshold_crossed = (counted * 100.0 / hosts.size) > limit
        else
          false
        end

      return false unless triggered

      @play_aborted = true
      hosts.each { |host| @halted_hosts << host.name }
      print_no_more_hosts_left if threshold_crossed && failed_hosts_present?(hosts)
      true
    end

    # Ansible's default callback prints this banner TWICE when
    # `max_fail_percentage:` ends the play: its linear strategy sends it
    # from the threshold check and then again from the "all hosts have
    # failed" check right below, which the threshold check's own
    # mark-every-host-failed just made true. `any_errors_fatal:` aborts
    # without printing anything - it never enters that block
    # (live-verified vs ansible-core 2.21.6, both for a failing task and
    # for a failing handler, the shape issue #1534 was filed for).
    private def print_no_more_hosts_left : Nil
      Krikri::OutputBanner.banner("NO MORE HOSTS LEFT")
      Krikri::OutputBanner.banner("NO MORE HOSTS LEFT")
    end

    # Ansible sends the banner only once _tqm._failed_hosts is non-empty.
    # A halted host is not automatically a FAILED one - `meta: end_host`
    # halts without booking any failure - so the recap's own failed
    # count is what decides it here.
    private def failed_hosts_present?(hosts : Array(Host)) : Bool
      hosts.any? { |host| (@results[host.name]? || {"failed" => 0})["failed"] > 0 }
    end

    # ansible warns a task's reserved-name vars/register from
    # VariableManager.get_vars - once the strategy reaches the task, not
    # during the load (issue #473). The parser parked the text on the
    # Task; print it here, just before the task's own banner, and clear
    # it so each Task object warns once no matter how many hosts iterate
    # it. Called only after the halt/abort breaks: a task the play never
    # reaches (an earlier failure ended it) stays silent, like real.
    private def flush_pending_reserved_warning(task : Task) : Nil
      return unless text = task.pending_reserved_warning
      task.pending_reserved_warning = nil
      STDERR.print text
    end

    # Real's free/host_pinned strategy loop raises as it DEQUEUES a task
    # whose action plugin declares BYPASS_HOST_LOOP (plugins/action/
    # pause.py, add_host.py): such a task bypasses the per-host loop, so
    # under free it would run once for every host in the inventory, which
    # real refuses. Being a strategy-level AnsibleError, it takes the
    # whole run down with the `[ERROR]:` line plus the task's Origin block
    # on stderr, no TASK banner, no PLAY RECAP and rc=1 - and it fires
    # before the task's own when:/check-mode handling, so a `when: false`
    # does not shield it (live-verified vs ansible-core 2.21.6, issue
    # #1810). `render` is that whole stderr block, built at the raise site
    # where the task's source position is still at hand.
    class BypassHostLoopFatalError < Exception
      getter render : String

      def initialize(message : String?, @render : String)
        super(message)
      end
    end

    # The action plugins (matched on their leaf name, like
    # CONTROLLER_SIDE_MODULES) that set BYPASS_HOST_LOOP.
    BYPASS_HOST_LOOP_ACTIONS = Set{"add_host", "pause"}

    # Set by whichever host first dequeues a BYPASS_HOST_LOOP task under
    # free/host_pinned, so the other hosts stop and #run_free can raise it
    # on the main fiber (see BypassHostLoopFatalError).
    @bypass_host_loop_fatal : BypassHostLoopFatalError? = nil

    private def check_free_strategy_bypass_host_loop!(task : Task) : Nil
      return unless free_strategy?
      return unless BYPASS_HOST_LOOP_ACTIONS.includes?(task.module_name.split('.').last)
      raise_bypass_host_loop_fatal(task)
    end

    # Whether the linear strategy runs this task for the FIRST host only -
    # an explicit `run_once:`, or an action plugin declaring
    # BYPASS_HOST_LOOP (the same set the free strategy refuses to run, see
    # check_free_strategy_bypass_host_loop!). Real folds both into one
    # `run_once` value in plugins/strategy/linear.py, so both go through
    # this one election; the call site's comment has the one thing the two
    # spellings do NOT share (the register copy).
    private def bypass_host_loop_elected?(task : Task) : Bool
      task.run_once? || BYPASS_HOST_LOOP_ACTIONS.includes?(task.module_name.split('.').last)
    end

    private def raise_bypass_host_loop_fatal(task : Task) : NoReturn
      action = task.action_name || task.module_name
      message = "The '#{action}' module bypasses the host loop, which is currently not " \
                "supported in the free strategy and would instead execute for every host " \
                "in the inventory list."
      render = String.build do |io|
        io << "[ERROR]: " << message << "\n"
        if pos = task_origin_position(task)
          io << ErrorBlock.origin_context(pos[:path], pos[:idx] + 1, pos[:col]) << "\n\n"
        end
      end
      raise BypassHostLoopFatalError.new(message, render)
    end

    # A `throttle:` value ansible-core's dispatch-time int() refuses. Real
    # raises it out of the strategy (plugins/strategy/__init__.py's
    # _queue_task), so it escapes the play entirely: `[ERROR]:` plus the
    # keyword VALUE's Origin block on stderr, no fatal: line, no PLAY
    # RECAP, exit 1 (live-verified vs 2.21.6, issue #1454). *render* is
    # that whole stderr block, built where the value's origin is still at
    # hand.
    class ThrottleConversionFatalError < Exception
      getter render : String

      def initialize(message : String?, @render : String)
        super(message)
      end
    end

    # `run_once:`/`any_errors_fatal:` templated by the linear strategy
    # (plugins/strategy/linear.py) raises AnsibleValueOmittedError when the
    # template resolves to omit - unlike Base.post_validate_attribute,
    # which would reset the keyword, this escapes the play with rc 1.
    class StrategyOmitFatalError < Exception
      getter render : String

      def initialize(message : String?, @render : String)
        super(message)
      end
    end

    # Real's per-host conversion of a task's effective `throttle:`
    # (task > block > play, see ThrottleValue), run where the strategy
    # queues the task - after its banner, before any when:/skip decision.
    private def validate_throttle!(task : Task, hosts : Array(Host)) : Nil
      value = task.throttle_value
      return unless value.written?
      raise_static_throttle_failure(value)
      expr = value.expr || return
      hosts.each do |host|
        vars = begin
          build_vars_context(task, host)
        rescue ex
          # A template/render failure in this host's context is reported by
          # the task's own execution path, so skip only its throttle check.
          # Anything else is a krikri bug and must propagate.
          raise ex unless render_failure?(ex)
          next
        end
        check_rendered_throttle(value, expr, vars, host)
      end
    end

    # `run_once:` is templated by the strategy before the task banner, and
    # `any_errors_fatal:` after it; both fail the whole run on an Omit
    # scalar instead of being converted.
    private def check_strategy_keyword_omit!(task : Task, keyword : String, hosts : Array(Host)) : Nil
      expr = keyword == "run_once" ? task.run_once_expr : task.any_errors_fatal_expr
      expr ||= task.templated_keywords[keyword]?
      return unless expr
      hosts.each do |host|
        vars = begin
          build_vars_context(task, host)
        rescue ex
          # See validate_throttle!: the execution path reports a template
          # failure for this host; anything else propagates.
          raise ex unless render_failure?(ex)
          next
        end
        rendered = begin
          VarSubstitutor.new(vars: vars, host_name: host.name).substitute(expr, strict: true)
        rescue ex
          # The strategy is what templates this keyword, so a failure here
          # ends the run; no task result exists for it to fail.
          if keyword_render_failure?(ex)
            raise StrategyOmitFatalError.new(ex.message.to_s, strategy_keyword_render(task, keyword, ex.message.to_s))
          end
          raise ex unless render_failure?(ex)
          next
        end
        next unless rendered == Krikri::OMIT_SENTINEL
        raise StrategyOmitFatalError.new("A template was resolved to an Omit scalar.", strategy_omit_render(task, keyword))
      end
    end

    private def strategy_keyword_render(task : Task, keyword : String, message : String) : String
      String.build do |io|
        io << "[ERROR]: " << message << "\n"
        if context = keyword_value_origin(task, keyword)
          io << context << "\n\n"
        end
      end
    end

    private def strategy_omit_render(task : Task, keyword : String) : String
      String.build do |io|
        io << "[ERROR]: A template was resolved to an Omit scalar.\n"
        if context = keyword_value_origin(task, keyword)
          io << context << "\n\n"
        end
        io << "Callers must be prepared to handle this value. This is most likely a bug in the code requesting templating.\n\n"
      end
    end

    # The implicit Gathering Facts task is a real queued task too, carrying
    # only the play's own value - and it is queued FIRST, so a play-level
    # `throttle:` int() refuses kills the run at its banner, before any
    # fact is gathered (live-verified vs 2.21.6). Its vars are the layers
    # that exist before the play's first task (the same ones its
    # connection keywords resolve against).
    private def validate_gather_throttle!(hosts : Array(Host)) : Nil
      value = @play_throttle_value
      return unless value.written?
      raise_static_throttle_failure(value)
      expr = value.expr || return
      hosts.each do |host|
        vars = begin
          gather_connection_var_layers(host).first
        rescue ex
          # See validate_throttle!: only an expected render failure skips
          # this host's gather-throttle check; bugs propagate.
          raise ex unless render_failure?(ex)
          next
        end
        check_rendered_throttle(value, expr, vars, host)
      end
    end

    # The value shapes int() refuses with no templating involved: a string
    # (its text quoted by the ValueError) or a null/list/dict (a TypeError
    # naming its Python type).
    private def raise_static_throttle_failure(value : ThrottleValue) : Nil
      if literal = value.literal
        detail = ThrottleValue.int_error(literal)
        raise_throttle_conversion(value, detail) if detail
      elsif python_type = value.python_type
        raise_throttle_conversion(value, ThrottleValue.type_error(python_type))
      end
    end

    # int() never sees anything but the rendered value, so a template that
    # fails to render aborts with the renderer's own message ("'nope' is
    # undefined", live-verified vs 2.21.6).
    private def check_rendered_throttle(value : ThrottleValue, expr : String, vars : Hash(String, JSON::Any), host : Host) : Nil
      rendered = begin
        VarSubstitutor.new(vars: vars, host_name: host.name).substitute(expr, strict: true)
      rescue e
        raise_throttle_conversion(value, e.message || expr)
      end
      if rendered == Krikri::OMIT_SENTINEL
        raise_throttle_omit_failure(value)
      end
      if detail = ThrottleValue.int_error(rendered)
        raise_throttle_conversion(value, detail)
      end
    end

    # Real's strategy wraps the templar's AnsibleValueOmittedError with its
    # own "Failed to convert the throttle value to an integer." AnsibleError,
    # so the block carries both records and the error's help text.
    private def raise_throttle_omit_failure(value : ThrottleValue) : NoReturn
      detail = "A template was resolved to an Omit scalar."
      message = "Failed to convert the throttle value to an integer: #{detail}"
      render = String.build do |io|
        io << "[ERROR]: " << message << "\n"
        if source = value.origin
          context = ErrorBlock.origin_context(source[0], source[1], source[2])
          io << "\nFailed to convert the throttle value to an integer.\n"
          io << context << "\n\n<<< caused by >>>\n\n"
          io << detail << "\n" << context << "\n"
          io << "\nCallers must be prepared to handle this value. This is most likely a bug in the code requesting templating.\n\n"
        end
      end
      raise ThrottleConversionFatalError.new(message, render)
    end

    private def raise_throttle_conversion(value : ThrottleValue, detail : String) : NoReturn
      message = "Failed to convert the throttle value to an integer: #{detail}"
      # A null `throttle:` has no source position to label - real's obj is
      # the None itself, which carries none - so its abort is the bare
      # [ERROR] line (live-verified vs 2.21.6).
      origin = value.python_type == "NoneType" ? nil : value.origin
      render = String.build do |io|
        io << "[ERROR]: " << message << "\n"
        if source = origin
          io << ErrorBlock.origin_context(source[0], source[1], source[2]) << "\n\n"
        end
      end
      raise ThrottleConversionFatalError.new(message, render)
    end

    # Modules ansible runs entirely on the controller, so no host
    # connection is ever opened for them. Matched on the leaf name: a
    # collection-qualified or ansible.legacy.-prefixed spelling has to
    # classify the same way as the bare one.
    #
    # Deliberately not "every module whose plugin upload was skipped":
    # PluginManager's CONTROLLER_ONLY_PLUGINS (fetch:,
    # wait_for_connection:) and synchronize: run from the controller but
    # each dials the target itself, so the host really is lost on them,
    # and reboot: has no plugin binary yet connects to issue the reboot.
    # group_by:/set_stats: are the inventory/recap-only pair
    # PluginManager's own collect_required_plugins excludes.
    CONTROLLER_SIDE_MODULES = Set{
      "debug", "assert", "fail", "set_fact", "pause", "add_host",
      "group_by", "set_stats",
    }

    # Whether *task* can run without ever touching the host's connection
    # (CONTROLLER_SIDE_MODULES plus the controller-only pseudo-modules).
    # run_task_batch's pre-marked-unreachable short circuit consults this:
    # such a task must still run on a host the eager pre-upload pass
    # booked, and the host is only reported lost at the first task that
    # really dials (issue #1706).
    private def controller_side_task?(task : Task) : Bool
      return true if task.meta? || task.include_vars? || task.validate_argument_spec?
      CONTROLLER_SIDE_MODULES.includes?(task.module_name.split('.').last)
    end

    # Whether run_task_batch must hand *task* to execute_task instead of
    # booking the eager pre-upload failure against *host* - true whenever
    # the task does not CERTAINLY connect. ansible evaluates a task's
    # keyword gates before it connects, so it runs (or fails) a task the
    # eager pass already killed; booking that reported the host's death
    # under a task's own banner and lost the recap's skipped=1 (issue
    # #1707; a per-host, per-TASK verdict, which the module-level
    # exemptions of #1687/#1703/#1706 cannot express).
    #
    # Two gate classes are decided by execute_task and cannot be settled
    # here, so they defer unconditionally:
    #   - a loop source: a lookup source must not run twice, and a
    #     `when:` over a loop is evaluated per ITEM with that item bound.
    #     Handing the task over costs at most the one real attempt ansible
    #     itself makes, after which the failed connection books the host
    #     for the tasks that follow as before.
    #   - `run_once:`: real elects one host in the strategy, so the other
    #     hosts print NOTHING for the task - execute_task's own election
    #     (shared with its copy_run_once_register handling) decides, and a
    #     non-elected host never dials.
    #
    # A plain `when:` verdict comes from the executor's own condition path
    # (build_vars_context + evaluate_when_items), never a second
    # evaluator: a `when:` that RAISES is a task ansible fails before
    # connecting, so the raise is not reported here - the booking is
    # dropped and the host handed to execute_task, which reports the
    # failure ONCE (a probe that reported it too would print it twice).
    # The rescue set is execute_task's own outward surface for the same
    # two calls (see its build_vars_context rescue); anything else would
    # crash the run where execute_task degrades to one failed task, so
    # keep them in step.
    #
    # A `when:` the probe DID evaluate is not evaluated again inside
    # execute_task: its verdict (and everything the evaluation emitted)
    # rides a #ProbeWhenVerdict that when_passes? consumes, so a
    # side-effectful `lookup()` in the clause runs once, exactly where
    # ansible runs it, and the clause's warnings/deprecations print
    # there too rather than ahead of the task banner (issue #1745).

    # What the eager pre-upload probe decided for one (task, host):
    # *deferred* drops the booking and hands the host to execute_task,
    # while *evaluated* marks a real `when:` verdict to carry over (see
    # ProbeWhenVerdict). A loop source, `run_once:` and a failing
    # build_vars_context defer without a clause verdict.
    record ProbeOutcome,
      deferred : Bool,
      evaluated : Bool = false,
      passes : Bool = false,
      error : WhenEvaluationError? = nil,
      false_condition : String? = nil,
      failed_when_clause : String? = nil

    # A `when:` verdict the pre-upload probe already reached, carried to
    # the task's own when_passes? call (issue #1745). *captured* and
    # *held* are what that evaluation emitted, replayed at the task's
    # display point because the probe claimed the warning dedupe keys and
    # held the deprecation blocks unclaimed for exactly this replay.
    record ProbeWhenVerdict,
      passes : Bool,
      error : WhenEvaluationError?,
      false_condition : String?,
      failed_when_clause : String?,
      captured : ResultDisplay::CapturedStderr,
      held : Array(Proc(Nil))

    private def task_may_not_dial?(task : Task, host : Host) : ProbeOutcome
      return ProbeOutcome.new(deferred: true) if task_has_any_loop?(task)
      # run_once: AND the BYPASS_HOST_LOOP actions (pause, add_host) - real
      # queues such a task for the first host only, so the hosts after it
      # print nothing and must not book an eager pre-upload failure either.
      return ProbeOutcome.new(deferred: true) if bypass_host_loop_elected?(task)
      return ProbeOutcome.new(deferred: false) unless task.when_condition

      begin
        vars_context = build_vars_context(task, host)
        if evaluate_when_items(task, vars_context, host)
          ProbeOutcome.new(deferred: false, evaluated: true, passes: true)
        else
          ProbeOutcome.new(deferred: true, evaluated: true, false_condition: @last_false_condition)
        end
      rescue ex : WhenEvaluationError
        ProbeOutcome.new(deferred: true, evaluated: true, error: ex,
          failed_when_clause: @last_failed_when_clause)
      rescue VariableSubstitutor::FilterEngine::UnknownFilterError
        # build_vars_context's own failure carries no clause verdict -
        # execute_task rebuilds it and degrades to the same clean failed
        # task, so the host is still handed over.
        ProbeOutcome.new(deferred: true)
      end
    end

    # Hands the probe's verdict for a deferred (task, host) to that
    # task's when_passes? call. The output rides along because the probe
    # claimed its literal warnings' dedupe keys and left its deprecation
    # blocks unclaimed, so only this replay can still print them.
    private def store_probe_when_verdict(task : Task, host : Host, outcome : ProbeOutcome,
                                         captured : ResultDisplay::CapturedStderr,
                                         held : Array(Proc(Nil))) : Nil
      @probe_verdict_task = task
      @probe_when_verdicts[host.name] = ProbeWhenVerdict.new(
        passes: outcome.passes,
        error: outcome.error,
        false_condition: outcome.false_condition,
        failed_when_clause: outcome.failed_when_clause,
        captured: captured,
        held: held,
      )
    end

    # The probe's verdict for this (task, host), consumed once: a second
    # evaluation (a loop item, a re-entered task) must run on its own.
    private def take_probe_when_verdict(task : Task, host : Host) : ProbeWhenVerdict?
      return nil unless current = @probe_verdict_task
      return nil unless current.same?(task)
      @probe_when_verdicts.delete(host.name)
    end

    # Applies a verdict the probe already reached (issue #1745): the
    # evaluation's captured output is replayed where the real one would
    # have raised it, and the verdict stands in for a second evaluation -
    # so a side-effectful `lookup()` in the clause runs once.
    #
    # The probe loops over every host, so @last_false_condition/
    # @last_failed_when_clause hold whichever host was probed last; this
    # host's own values ride the verdict and are restored here before the
    # skip/raise bookkeeping reads them.
    private def apply_probe_when_verdict(task : Task, host : Host, verdict : ProbeWhenVerdict,
                                         vars_context : Hash(String, JSON::Any), item_label : String?,
                                         defer_stats : Bool, defer_display : Bool, item : JSON::Any?) : Bool
      @last_false_condition = verdict.false_condition
      @last_failed_when_clause = verdict.failed_when_clause
      verdict.captured.replay_into_current_context
      verdict.held.each(&.call)
      if error = verdict.error
        raise error
      end
      return true if verdict.passes

      if item_label.nil? && task.no_log_expr && !defer_display
        resolve_task_no_log(task, vars_context)
      end
      perform_skip(task, host, item_label, defer_stats, defer_display, item, vars_context)
      false
    end

    # What the probe emitted for hosts the eager pass booked, printed
    # under the task's banner ahead of their unreachable report - the
    # point ansible's own evaluation raises it (issue #1745).
    private def flush_pending_probe_output(pending : Array({ResultDisplay::CapturedStderr, Array(Proc(Nil))})) : Nil
      pending.each do |captured, held|
        captured.emit
        held.each(&.call)
      end
    end

    # Ansible's TaskExecutor builds the task result from the
    # AnsibleConnectionFailure itself before the strategy registers it:
    # unreachable=True, failed omitted (so UnifiedTaskResult exports
    # failed: false), plus the exception placeholder and "Task failed: ..."
    # msg. The eager pre-upload pass books the unreachable without running
    # execute_task, so it has to build and register that same result here
    # (issue #3771).
    private def register_unreachable_result(task : Task, host : Host, msg : String) : Nil
      register_name = task.register
      return unless register_name
      return if register_name.empty?
      result = JSON.parse({
        "changed"     => false,
        "exception"   => "(traceback unavailable)",
        "failed"      => false,
        "msg"         => msg,
        "unreachable" => true,
      }.to_json)
      register_result(host, register_name, result)
    end

    # Emits Ansible's UNREACHABLE! line for *host* and books it as
    # either ignored (ignore_unreachable:) or unreachable, halting the
    # host in the latter case.
    private def run_task_batch(tasks : Array(Task), hosts : Array(Host)) : Nil
      ensure_grouped(tasks)

      tasks.each do |task|
        # A verdict belongs to the pass that produced it and the task it
        # was probed for: anything still here was never consumed (the
        # task was dropped before execute_task saw it).
        @probe_when_verdicts.clear
        @probe_verdict_task = nil
        next unless step_allows?(task)

        # A host known to be unreachable produces an unreachable result
        # for every task, exactly as Ansible does when the
        # connection keeps failing - and `ignore_unreachable: true`
        # makes that one ignored rather than fatal, letting the host go
        # on to the next task.
        #
        # The booking happens HERE (so the abort/halt decisions below
        # see it) but the report itself prints after the task banner:
        # ansible prints the banner first and the per-host results under
        # it - a fatal printed before the banner (or before the PLAY
        # banner, when this used to print straight from the pre-upload
        # pass) is a krikri-visible divergence (live-verified vs
        # ansible-core 2.19.11).
        pending_unreachable = [] of Host
        pending_unreachable_names = Set(String).new
        ignored_unreachable = [] of Host
        # A task delegated to another host never uses THIS host's
        # connection, so a host the pre-upload pass already booked
        # UNREACHABLE must not swallow it. ansible-playbook runs the
        # delegated task and loses the host at the first task that does
        # NOT delegate - a play whose only remote module sat in a handler
        # lost its `delegate_to: localhost` task to a pre-upload failure
        # printed under that task's banner (issue #1687).
        # The booking stays: the host is still unreachable for every task
        # that connects, and the recap/exit code count it as soon as one
        # fails.
        delegated_away = !task.delegate_to.nil?
        # A controller-side task - debug:, set_fact:, assert:, meta:,
        # include_vars:, ... - never opens this host's connection either,
        # so the booking must not swallow it: ansible runs it and loses
        # the host at the first later task that really dials, which is
        # where the UNREACHABLE! and the recap's unreachable=1 belong
        # (issue #1706, live-verified vs 2.21.6).
        controller_side = controller_side_task?(task)
        # A task that only expands into other tasks - block:,
        # include_tasks:, include_role: - never dials the host itself.
        # ansible has no eager upload pass, so it runs the expansion and
        # loses the host at the first CHILD that actually connects:
        # booking the pre-upload failure here reported it under the
        # wrapper's banner and dropped every child, including ones that
        # delegate away (issue #1703). The children run this same short
        # circuit; the host stays booked either way.
        descends = task.block? || task.include_tasks? || task.include_role?
        # A task ansible may skip before it ever connects - `when:` false,
        # or a loop with no item - must not be booked: the executor
        # evaluates the condition/loop source BEFORE the connection is
        # opened, so booking the pre-upload failure here reported
        # UNREACHABLE! under a task ansible prints `skipping:` for and
        # lost the recap's skipped=1 (issue #1707, live-verified vs
        # 2.21.6). Collected per host and released below, exactly like a
        # controller-side task's booking.
        deferred_hosts = Set(String).new
        # What the probe emitted for hosts it BOOKED. It prints under the
        # task's banner, ahead of their unreachable reports, where
        # ansible's own evaluation raises it - printing it at probe time
        # put the block above the banner, even above the PLAY banner for
        # the first task (issue #1745).
        pending_probe_output = [] of {ResultDisplay::CapturedStderr, Array(Proc(Nil))}
        hosts.each do |host|
          next unless @unreachable_hosts.includes?(host.name)
          next if @halted_hosts.includes?(host.name)
          next if delegated_away || descends || controller_side
          # The probe evaluates this host's `when:` ahead of the task, so
          # everything that evaluation emits is held. The fact/vars-dict
          # blocks need the deferral scope too: their emitter claims the
          # clause's operation record BEFORE the stderr funnel, so a
          # capture alone would silence the real evaluation instead of
          # holding it. A deferred host's output rides its verdict into
          # execute_task; a booked host's is emitted under the banner.
          outcome = ProbeOutcome.new(deferred: false)
          held = [] of Proc(Nil)
          probe_capture = ResultDisplay.capture_stderr do
            ResultDisplay.begin_deferred_fact_deprecations
            begin
              outcome = task_may_not_dial?(task, host)
            ensure
              held = ResultDisplay.take_deferred_fact_deprecations
            end
          end
          if outcome.deferred
            deferred_hosts << host.name
            if outcome.evaluated
              store_probe_when_verdict(task, host, outcome, probe_capture, held)
            else
              # No clause verdict to carry (a loop source, run_once:, or
              # build_vars_context's own failure). The literal warnings
              # claim their run-wide dedupe where they are emitted, so a
              # re-run cannot print them again - replay them rather than
              # lose them; a held deprecation block claims at replay and
              # the path execute_task takes re-raises it unclaimed.
              probe_capture.emit_warnings_only
            end
            next
          end
          pending_probe_output << {probe_capture, held}

          no_log = resolve_task_no_log(task, build_vars_context(task, host))
          unreachable_msg = report_unreachable(task, host, @unreachable_ssh_errors[host.name]?, no_log: no_log, emit: false)
          register_unreachable_result(task, host, unreachable_msg)
          pending_unreachable << host
          pending_unreachable_names << host.name
          ignored_unreachable << host if task.ignore_unreachable?
        end

        # An ignored unreachable does NOT put the host in ansible's
        # `_unreachable_hosts` (it only pops a host it had marked), so the
        # host stays in the play and the NEXT task tries the connection
        # again: a controller-side task (debug:, set_fact:, ...) then
        # succeeds, while a connecting one books its own unreachable -
        # exactly what ansible reports (issue #1680).
        ignored_unreachable.each { |host| @unreachable_hosts.delete(host.name) }
        # The booking a controller-side task survives has to be released
        # the same way, not merely skipped: it exists only because krikri
        # dialed ahead of ansible, and leaving it booked made a later task
        # ansible never runs - a remote task whose `when:` is false, say -
        # report an UNREACHABLE! of its own (issue #1706). The first task
        # that really dials loses the host for real, with its own ssh
        # error. A halted host keeps its booking: that one really was
        # lost, and ansible runs nothing else for it.
        if controller_side
          hosts.each do |host|
            next if @halted_hosts.includes?(host.name)
            @unreachable_hosts.delete(host.name)
          end
        end
        # A probe-deferred host releases it for the same reason: the
        # booking exists only because krikri dialed ahead of ansible, and
        # ansible keeps the host in the play until some task actually
        # connects (issue #1707). A host whose task then really dials
        # books itself again the moment that attempt fails.
        deferred_hosts.each do |name|
          @unreachable_hosts.delete(name) unless @halted_hosts.includes?(name)
        end

        # any_errors_fatal:/max_fail_percentage: are evaluated BETWEEN
        # tasks: once the threshold is crossed the play stops for every
        # host, not just the ones that failed. Checked here rather than
        # at the end so the very next task is the one that does not run.
        break if abort_play?(hosts)

        # Unreachable hosts are excluded from EXECUTION as well as from
        # the halted set: report_unreachable above has already booked the
        # result, and an ignore_unreachable: host stays un-halted on
        # purpose - without this it would fall through to a real SSH
        # attempt and hang on the connection it is already known to fail
        # (for THIS task only - see ignored_unreachable above, which removes
        # the host from the set for the tasks that follow).
        # A delegated task (delegated_away above), a descending one
        # (descends above) and a controller-side one (controller_side
        # above) are the exceptions: the first executes on its delegate's
        # connection, the second hands the host down to its children, and
        # the third never connects at all - so the origin's known
        # unreachability must not drop any of them from this set. A host
        # that already FAILED an earlier child is in @halted_hosts and
        # stays excluded.
        # meta: end_role rejections are applied SEPARATELY (below), not
        # folded into this set: a role-ended host recovers for every task
        # outside that role, so it must never trip the all-hosts-done
        # break that a genuinely halted play legitimately ends on.
        untouched_by_this_task = delegated_away || descends || controller_side
        halt_rejected = hosts.reject do |host|
          @halted_hosts.includes?(host.name) || (@unreachable_hosts.includes?(host.name) && !untouched_by_this_task) || pending_unreachable_names.includes?(host.name)
        end

        # Once every host in scope is halted/unreachable, Ansible ends
        # the play right there rather than continuing to print empty "TASK
        # [...]" banners for the remaining tasks - a host can't become
        # active again within this same task list (only rescue:/always:
        # temporarily un-halt, and those run via their own separate
        # run_task_batch call). Found via geerlingguy.raspberry-pi: a
        # single-host play kept printing banners for every task after its
        # one host failed and halted. The task whose booking made them
        # unreachable still prints its banner and those hosts' reports
        # (pending_unreachable non-empty) - ansible shows
        # "TASK [Gathering Facts]" + the fatal, not a bare fatal.
        break if halt_rejected.empty? && pending_unreachable.empty?

        flush_pending_reserved_warning(task)

        # Same treatment role_ended's filter gets: a host whose per-host
        # dependency dedup already credits this identity to an earlier
        # occurrence produces NOTHING for this task (issue #320) - not a
        # `skipping:` line, not a failing/included line, and not a banner
        # when it's the only kind of host left, matching real's silent
        # batch drop for a role that ran before.
        active_hosts = halt_rejected.reject do |host|
          role_ended_for_host?(task, host) || role_dep_dedup_skipped_for_host?(task, host)
        end
        # Every active host had this role ended for it - a fully consumed
        # task prints nothing at all (Ansible's silent iterator
        # consume), but later tasks outside the role still run - unless
        # this task also owes pending unreachable reports, which print
        # under the task's banner like any other per-host result.
        if active_hosts.empty?
          unless pending_unreachable.empty?
            unless @adhoc || (task.include_role? && task.is_static_import?)
              Krikri::OutputBanner.banner("#{task_banner_kind} [#{render_task_display_label(task, hosts.first)}]")
              print_task_path(task)
            end
            flush_pending_probe_output(pending_probe_output)
            flush_pending_unreachable(pending_unreachable)
          end
          next
        end

        render_strategy_action_reads(task, active_hosts.first? || hosts.first)
        check_strategy_keyword_omit!(task, "run_once", active_hosts)

        if task.block?
          flush_pending_probe_output(pending_probe_output)
          flush_pending_unreachable(pending_unreachable)
          execute_block_multi(task, active_hosts)
          next
        end

        if task.include_tasks? && !task.run_once?
          flush_pending_probe_output(pending_probe_output)
          flush_pending_unreachable(pending_unreachable)
          if task_has_loop?(task)
            execute_include_tasks_looped_multi(task, active_hosts)
          else
            execute_include_tasks_multi(task, active_hosts)
          end
          next
        end

        # The banner prints once per task, not per host - Ansible's
        # own convention - so a templated name is rendered against
        # whichever host will actually run first (matches this file's
        # existing `run_once`-style "first host" precedent elsewhere).
        # A static import_role: (Task#is_static_import) gets no banner of
        # its own, same as block: above - only the included role's own
        # tasks do (see is_static_import's own comment).
        unless @adhoc || (task.include_role? && task.is_static_import?)
          display_host = active_hosts.first? || hosts.first
          task_display_name, task_display_label = render_task_display_names(task, display_host)
          emit_action_plugin_import_deprecations(task)
          # Under free/host_pinned ansible's default callback prints the
          # task banner LAZILY, on the task's first result line, and a
          # meta: task produces no result line at all unless its own when:
          # skips it - so real shows no banner for one (live-verified vs
          # ansible-core 2.21.6, issue #1500). perform_skip prints the
          # banner and task path for the skipped shape.
          deferred_meta_banner = free_strategy? && task.meta?
          unless deferred_meta_banner
            Krikri::OutputBanner.banner("#{task_banner_kind} [#{task_display_label}]")
          end
          # The profile_tasks aggregate callback's per-task timestamp line
          # fires here too - banner or no banner (under the oneline stdout
          # callback the banner itself is suppressed but the timestamp
          # line still prints, live-verified), and handlers/facts get the
          # same treatment at their own banner sites.
          Krikri::ProfileTasks.record_task_start(task, task_display_name)
          print_task_path(task) unless deferred_meta_banner
        end
        # The buffered unreachable reports go under the banner, before
        # the reachable hosts' results - a refused connection completes
        # long before a real task does, so ansible's result order puts
        # the fatal line first (live-verified vs 2.19.11). The probe's
        # warnings/deprecation block for those hosts print first, exactly
        # where ansible's own evaluation raises them (issue #1745).
        flush_pending_probe_output(pending_probe_output)
        flush_pending_unreachable(pending_unreachable)

        # `throttle:` is converted by the strategy as it queues a task for
        # a host, BEFORE the task's when:/skip handling ever runs - so an
        # unconvertible value takes the whole run down here, whatever the
        # task would have done (live-verified vs 2.21.6: a play-level
        # `throttle: kpg-many` prints the first task's banner and then
        # exits 1 with no result line at all). The dispatch points whose
        # banner lives elsewhere (a when:-false block's children, an
        # include_tasks:) convert at that banner instead - see
        # print_skipped_tasks and execute_include_tasks_multi.
        #
        # A static import_role: is no task of its own in real - it expands
        # to the role's tasks, each queued (and converted) under its own
        # banner - so the wrapper must not convert ahead of the children
        # whose banner real shows.
        validate_throttle!(task, active_hosts) unless task.include_role? && task.is_static_import?
        check_strategy_keyword_omit!(task, "any_errors_fatal", active_hosts) unless task.include_role? && task.is_static_import?

        # real's linear strategy dispatches a meta: flush_handlers for every
        # host - each dispatch prints its own banner and META: line - and
        # only then advances its hosts to the handlers. The flush branch
        # therefore only marks the flush pending here; the handlers run once
        # this task's host loop is done (below). free/host_pinned run a
        # host's handlers within that host's own iterator, so they keep the
        # immediate flush.
        @meta_flush_deferred = !free_strategy? && task.meta? && task.meta_action == "flush_handlers"
        if task.include_role? && !task.run_once? && active_hosts.size > 1
          # Both include_role: forms run their loaded tasks on every host in
          # lockstep. A dynamic include_role: because Ansible expands it per
          # host group (issue #1240); a static import_role: because Ansible
          # splices its tasks into the play itself, so the linear strategy
          # still walks one role task at a time across every host (issue
          # #1389) - running the whole role for one host first reordered side
          # effects for run_once:/throttle:/any later cross-host task.
          # run_once: keeps its own single-host election in execute_task.
          execute_include_role_multi(task, active_hosts)
        elsif @forks > 1 && task_forkable?(task) && active_hosts.size > 1 && task.throttle_value.value != 1 && (task.debugger || @debugger).nil? && !debug_strategy?
          run_task_for_hosts_in_parallel(task, active_hosts)
        else
          active_hosts.each { |host| execute_task(task, host) }
        end

        deferred_flush = @meta_flush_deferred
        @meta_flush_deferred = false
        if deferred_flush && @meta_flush_pending
          @meta_flush_pending = false
          run_handlers
        end
      end
    end

    # Splits *hosts* by *task*'s own when: (true unless a when: is
    # actually present - matches ConditionalEvaluator's own default).
    # Shared by execute_block_multi and execute_include_tasks_multi,
    # both of which need to separate hosts that skip the whole nested
    # list from ones that actually run it before batching the latter.
    # *inherit_on_error*: a block:'s when: is inherited by its children,
    # so a condition that RAISES must be pushed down and re-raised once
    # per child task rather than failing the block as a unit - see
    # execute_block's own rescue for the live-verified semantics. The
    # include_tasks: caller leaves this false: there, Ansible fails
    # the single include task itself (verified live, round173), so the
    # swallow path below is already correct for it.
    # *skip_conditions*, when given, collects each skipped host's own failing
    # when: clause - the batched include_tasks caller needs it to register the
    # skip result per host (issue #888) after this method has moved on to
    # later hosts, by which time @last_false_condition no longer holds that
    # host's clause.
    # *flush_held_fact_deprecations*, when true, marks the caller as holding
    # this batch's fact readings (a dynamic include's when:): a host whose
    # clause RAISES prints the readings it captured before its own failure
    # line (live-verified vs 2.21.6, issue #1900: adminsnzh.update_el8's
    # `include_tasks: rhel.yml` guarded by `when: ansible_lsb.id == ...` on a
    # host whose ansible_lsb has no `id` prints the INJECT_FACTS_AS_VARS
    # block ahead of the "object of type 'dict' has no attribute 'id'"
    # error), so the buffer is flushed there rather than at the batch's end.
    private def partition_by_when(task : Task, hosts : Array(Host), inherit_on_error : Bool = false, skip_conditions : Hash(String, String)? = nil, flush_held_fact_deprecations : Bool = false) : {Array(Host), Array(Host)}
      return {hosts, [] of Host} unless task.when_condition

      run_hosts = [] of Host
      skip_hosts = [] of Host
      hosts.each do |host|
        vars_context = nil
        begin
          vars_context = build_vars_context(task, host)
        rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
          # Same degrade-to-one-clean-failed-task shape as execute_task's
          # own build_vars_context rescue and the include_
          # tasks/include_role/include_vars paths' own rescues: the task's
          # own `vars:` block used an unknown filter, Ansible fails
          # just that task with "No filter named 'X'." - a raise here only
          # affects THIS host (same as the WhenEvaluationError rescue
          # below); the failed host is excluded from both run_hosts and
          # skip_hosts. (inherit_on_error's push-down-to-children doesn't
          # apply: the error is deterministic, so every child would fail
          # the same way - swallow once per host instead.)
          if flush_held_fact_deprecations
            ResultDisplay.finish_deferred_fact_deprecations(flush: true)
          end
          swallow_when_error(task, host, WhenEvaluationError.new(ex.message || "Failed to render task vars"), pre_keyword: false)
        end
        next if vars_context.nil?
        begin
          if evaluate_when_items(task, vars_context, host)
            if inherit_on_error
              # Ansible re-evaluates the block's when: on every child.
              inherit_block_when(task, task.block_tasks)
              inherit_block_when(task, task.rescue_tasks)
              inherit_block_when(task, task.always_tasks)
            end
            run_hosts << host
          else
            skip_hosts << host
            if conditions = skip_conditions
              conditions[host.name] = @last_false_condition || ""
            end
          end
        rescue ex : WhenEvaluationError
          # A raise here only affects THIS host - every other host in
          # *hosts* still gets partitioned normally.
          if inherit_on_error
            inherit_block_when(task, task.block_tasks)
            inherit_block_when(task, task.rescue_tasks)
            inherit_block_when(task, task.always_tasks)
            run_hosts << host
          else
            # Fails cleanly for this one host (stats/halt/register/print
            # via swallow_when_error, respecting its own ignore_errors:).
            # The failed host is excluded from both run_hosts and
            # skip_hosts - it's already been fully accounted for, unlike
            # a genuine skip.
            if flush_held_fact_deprecations
              ResultDisplay.finish_deferred_fact_deprecations(flush: true)
            end
            swallow_when_error(task, host, ex)
          end
        end
      end
      {run_hosts, skip_hosts}
    end

    # Multi-host counterpart to execute_block: batches block_tasks/
    # rescue_tasks/always_tasks across every host in *hosts* at once via
    # run_task_batch, instead of running the whole block one host at a
    # time. Per-host bookkeeping (failed/rescued counts, @halted_hosts)
    # mirrors execute_block's own single-host logic exactly, just driven
    # off host sets instead of one host.
    private def run_task_for_hosts_in_parallel(task : Task, hosts : Array(Host)) : Nil
      # throttle: caps concurrency for this task BELOW --forks -
      # Ansible's own semantics (it never raises the limit, only lowers
      # it). A throttle of 1 makes the task effectively serial.
      max_parallel = Math.min(hosts.size, @forks)
      max_parallel = Math.min(max_parallel, task.throttle_value.value) if task.throttle_value.value > 0
      max_parallel = 1 if max_parallel < 1
      pool = ensure_host_worker_pool(hosts)
      gate = Channel(Nil).new(max_parallel)
      max_parallel.times { gate.send(nil) }
      buffers = Hash(String, IO::Memory).new
      done = Channel(String).new(hosts.size)

      hosts.each do |host|
        pool[host.name].send(WorkMessage.new(task, host, buffers, done, gate))
      end

      # Printed as each host FINISHES, not in host order afterwards -
      # ansible-playbook reports the fast host first when a slower
      # one is still working, and this engine used to hold everything
      # back and then print in inventory order. Each host's output is
      # still flushed as one buffered block, so completion order costs
      # nothing in readability: concurrent hosts still cannot interleave
      # mid-task.
      hosts.size.times do
        finished = done.receive
        if buffer = buffers[finished]?
          print buffer.to_s
        end
      end
    end

    # SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #22: ensure a
    # persistent worker fiber exists for every host in `hosts`,
    # creating any missing entries in `@host_worker_pool` on demand.
    # Idempotent: callers can invoke this freely without spawning
    # duplicate workers. The worker loop is `receive -> gate.receive ->
    # execute_task -> store result -> signal done -> gate.send`, which
    # preserves the same parallelism-bounded-by-`@forks` semantics the
    # old per-call `spawn` pattern had (gate is consulted per-task, not
    # per-host).
    private def ensure_host_worker_pool(hosts : Array(Host)) : Hash(String, Channel(WorkMessage))
      hosts.each do |host|
        next if @host_worker_pool.has_key?(host.name)
        channel = Channel(WorkMessage).new
        @host_worker_pool[host.name] = channel
        spawn do
          loop do
            msg = channel.receive
            msg.gate.receive
            buffer = IO::Memory.new
            OutputRouting.redirect_current_fiber_to(buffer)
            escaped : Exception? = nil
            begin
              execute_task(msg.task, msg.host)
            rescue ex
              escaped = ex
            ensure
              # The dispatcher blocks on done.receive until this host's
              # name arrives, so the result handoff MUST happen even when
              # execute_task raises - sending outside the ensure turned
              # any escaping exception into a permanent dispatcher hang
              # (the worker fiber died silently and the run never
              # finished).
              OutputRouting.clear_current_fiber_redirect
              msg.results[msg.host.name] = buffer
              msg.done_signal.send(msg.host.name)
              msg.gate.send(nil)
            end
            if ex = escaped
              # The worker is still alive (the ensure above completed the
              # handshake), but its per-task contract was broken by the
              # exception, so retire it - the next ensure_host_worker_pool
              # call respawns a fresh fiber - and let the exception escape
              # as this fiber's uncaught exception, aborting the run the
              # same way the single-host path would.
              @host_worker_pool.delete(msg.host.name)
              raise ex
            end
          end
        end
      end
      @host_worker_pool
    end

    private def execute_task(task : Task, host : Host) : Nil
      # Named for the duration of the task so a controller-side plugin the task
      # triggers (a role-local filter plugin's import, see
      # PythonFilterRunner#with_worker_task) can report its direct stderr writes
      # the way real's WorkerProcess does - naming this host and task.
      label = -> { "TASK: #{task_role_prefix(task)}#{render_task_name_for_display(task, host)}" }
      PythonFilterRunner.with_worker_task(host.name, label) do
        with_task_inherited_loop_item_fact(task) do
          execute_task_body(task, host)
        end
      end
    end

    private def execute_task_body(task : Task, host : Host) : Nil
      # A `meta: end_role` for this host consumes every remaining task of
      # the calling role silently - no banner, no result, no recap
      # counter (Ansible's iterator peek/consume behavior). The
      # check sits here, the single funnel every task path (top-level
      # loop, blocks, nested include_role/include_tasks lists) goes
      # through, so the run loop's own active_hosts rejection above only
      # exists to keep the banner from printing for fully-consumed tasks.
      return if role_ended_for_host?(task, host)
      return if role_dep_dedup_skipped_for_host?(task, host)

      return execute_block(task, host) if task.block?
      if task.meta?
        # `when:` on a meta: task was previously never evaluated at all -
        # latent since meta: shipped (clear_facts/flush_handlers are
        # rarely when:-gated in practice), surfaced adding end_host/
        # end_play, whose whole point is frequently being conditional
        # per host. Verified against ansible-playbook: a when:-false
        # meta: task prints "skipping: [host]" but - like every other
        # meta: outcome - does NOT bump the recap's skipped= counter
        # (defer_stats: true), unlike an ordinary task's when: skip.
        #
        # EXCEPT the actions real refuses a when: for (see
        # meta_ignores_when?): those are never gated at all - the action
        # runs whatever the conditional says (a false or even a raising
        # one), which is why that conditional must not be evaluated here
        # either.
        #
        # An unrecognized action aborts the run before real ever reaches
        # a conditional, so it must be validated ahead of this gate too -
        # a false `when:` would otherwise turn the abort into a skip
        # (see validate_meta_action).
        validate_meta_action(task)
        # In the LINEAR strategy every action real does not dispatch per
        # host is run_once: it breaks the host loop right after the first
        # dispatch, so the action's own `when:`, its skip line and its
        # META: line exist for the first host alone - no banner, no line,
        # nothing for the rest of the play's hosts. free/host_pinned have
        # no such break (their strategy calls _execute_meta once per host),
        # so there every action keeps its per-host dispatch (issue #2633).
        return if !meta_per_host_dispatch?(task) && !free_strategy? && !first_meta_dispatch?(task)
        if meta_ignores_when?(task)
          execute_meta(task, host)
          return
        end
        vars_context = build_vars_context(task, host)
        begin
          passes = when_passes?(task, vars_context, host, defer_stats: true)
        rescue ex : WhenEvaluationError
          # Real's strategy evaluates a meta: task's when: itself and lets
          # a raise escape the run entirely - see meta_when_fatal.
          raise meta_when_fatal(task, host, ex)
        end
        execute_meta(task, host) if passes
        return
      end

      # run_once: only ONE host in the play actually executes it; later
      # hosts get no output/stats at all, matching Ansible - but
      # still pick up whatever it registered, so later tasks on those
      # hosts can reference the same variable. Which host executes is
      # elected on first arrival (the first host to reach this point for
      # this task) rather than pinned to the literal first inventory
      # host - if that host is unreachable/halted the task used to never
      # run anywhere, while Ansible runs it on the first *active*
      # host. Election is safe under cooperative scheduling: the
      # check-and-set below has no yield point between the read and the
      # write.
      #
      # The include/action dispatches below sit AFTER this election: real
      # elects run_once: tasks in the strategy, before any executor runs,
      # so a `run_once: true` include_tasks:/include_role:/include_vars:
      # is loaded and run for the first host only (live-verified vs
      # 2.21.6, issue #1467: an imported role's tasks ran on every host).
      #
      # The election is LINEAR-only: free/host_pinned refuses run_once:
      # instead, warning and running the task on every host
      # (warn_free_strategy_run_once, issue #2459) - there each host keeps
      # its own result and its own register, like any other task.
      #
      # A BYPASS_HOST_LOOP action (pause, add_host) rides the same
      # election: real's linear strategy computes
      # `run_once = action.BYPASS_HOST_LOOP or templar.template(task.run_once)`
      # and breaks its host loop after queueing the first host, so a
      # two-host play's pause prints ONE "Pausing for N seconds" and ONE
      # `ok:`, the other hosts get no stats at all (recap counts the task
      # only for that host) and a failing one fails the play the same way
      # (bypass_host_loop_elected?). Unlike an explicit `run_once: true`,
      # though, the register is NOT copied to the other hosts: real's
      # `_process_pending_results` reads run_once off the task the WORKER
      # pickled, which for the implied form was queued before the strategy
      # set it, so get_task_hosts returns just that host (live-verified vs
      # 2.21.6: a second task's `{{ r is defined }}` is False on the other
      # hosts for pause, True for the same task with run_once: true - issue
      # #2657).
      if bypass_host_loop_elected?(task) && !free_strategy?
        @run_once_elected[task] ||= host.name
        if @run_once_elected[task] != host.name
          copy_run_once_register(task, host) if task.run_once?
          return
        end
      end

      return execute_include_tasks(task, host) if task.include_tasks?
      return execute_include_role(task, host) if task.include_role?
      if task.include_vars? || task.validate_argument_spec?
        execute_self_booking_action(task, host)
        return
      end

      # An earlier group member's trigger may have already built this
      # exact context while preparing this task's own batch step
      # (execute_batch_group prepares every member up front) - reuse it
      # instead of paying for VariableContext.build + facts merge again.
      vars_context = @batch_cache[host.name]?.try(&.[task]?).try(&.[1])
      unless vars_context
        begin
          # loop_lenient_vars: a looped task's vars: render with `item`
          # unbound here, but Ansible only ever evaluates a looped
          # task's vars: per actual iteration - a zero-iteration loop
          # (stackhpc.luks round 960004) never evaluates them at all, and
          # a non-empty loop re-renders them per item inside the loop
          # paths. See build_vars_context's loop_lenient_vars comment.
          vars_context = build_vars_context(task, host, loop_lenient_vars: task_has_loop?(task))
        rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
          # An unknown filter name raises while COMPILING a template, and
          # ansible-core only compiles a task-level `vars:` entry at the
          # render that consumes it, so render_task_vars keeps such a value
          # raw and the failure surfaces at its use site (see its own
          # rescue, issue #2176). This stays as the net for any raise that
          # still escapes the vars build: rather than crashing the whole
          # process with an unhandled exception it fails this one task
          # (recapped failed=1), the same degrade-to-failed-task shape the
          # loop-source resolution failure rescue below uses.
          finish_single_task(task, host, when_error_result(WhenEvaluationError.new(ex.message || "Failed to render task vars"), task, host))
          return
        end
      end

      # delegate_to: run the module against a different host's connection
      # while vars/facts/register/stats stay attributed to `host` - resolved
      # here (not at parse time) since it may be templated and needs the
      # variable context to substitute against.
      # One substitutor for this (task, host), built only where it will
      # actually be used. The constructor copies the whole vars hash and
      # adds the magic variables, and nothing between here and
      # execute_task_once mutates vars_context (verified for
      # resolve_delegate_host / resolve_fileglob / resolve_loop_template),
      # so the instances this path used to build were copies of an
      # identical thing.
      #
      # Deliberately *not* built unconditionally up front: the loop and
      # until: paths below return before ever reaching execute_task_once
      # and build their own per item / per attempt, so an eager instance
      # here would be pure waste for every looped task - which measured
      # as a real regression when tried that way.
      #
      # apply_changed_failed_when still builds its own, and must: it
      # evaluates against a different context (see there).
      shared_sub = nil.as(VarSubstitutor?)
      # Loop-SOURCE resolution runs against the alias-free snapshot (Ansible's own scoping - see #synthesize_legacy_ssh_aliases), while
      # delegate_to: and everything downstream of loop resolution keeps
      # the full task-arg context.
      loop_vars_context = loop_source_vars_context(task, host, vars_context)
      if task.delegate_to || task.loop_kw.fileglob || task.loop_kw.file
        shared_sub = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      end

      # A looped task's delegate_to: may reference the loop variable
      # (geerlingguy.kubernetes' `delegate_to: "{{ item }}"`), which is not
      # bound yet here - so the strict check runs on the per-item
      # re-resolution inside execute_looped_task instead, and this
      # pre-loop resolution stays lenient for looped tasks exactly as
      # before.
      exec_host = if task.delegate_to && !task_has_loop_source?(task)
                    begin
                      resolve_delegate_host(task, host, vars_context, shared: shared_sub, strict: true)
                    rescue ex : WhenEvaluationError
                      # Ansible templates delegate_to: BEFORE when:, so a
                      # delegate template that fails (undefined variable, a
                      # dict missing a key) fails the task even when the
                      # when: is False - live-verified vs 2.19.11, issue
                      # #661 (wittdennis.kubernetes_node_uncordon's "Wait
                      # for cilium": when False by default, delegate group
                      # undefined, real prints the fatal [ERROR] block and
                      # aborts the play).
                      if ex.is_a?(EmptyDelegateError)
                        emit_empty_delegate_error_block(task)
                        # Only the fatal line's `host -> target` label is read from
                        # this host: ansible prints the raw delegate_to: text there.
                        label_host = Host.new(task.delegate_to.to_s, ENV["USER"]? || "root", 22)
                        finish_single_task(task, host, loop_error_result(ex, task), vars_context: vars_context, exec_host: label_host)
                        return
                      end
                      finish_delegate_template_failure(task, host, ex, vars_context)
                      return
                    end
                  else
                    resolve_delegate_host(task, host, vars_context, shared: shared_sub)
                  end

      # with_fileglob/with_file need a substitutor (for {{ vars }} in the
      # pattern) and the filesystem, so they can only be resolved here,
      # not at parse time. loop_kw.template is a loop:/with_*: keyword given
      # as "{{ some_var }}" instead of a literal list/dict - also only
      # resolvable once the variable context exists.
      #
      # prepare_loop_items is the shared loop-source + strict item-render
      # funnel the handler path also calls (issue #3497): a genuinely
      # undefined/wrong-type loop source now fails the task (round174
      # matrix) instead of silently running once with an unbound `item`.
      prepared = prepare_loop_items(task, host, loop_vars_context)
      if ex = prepared.error
        if ex.is_a?(LoopTypeError) || ex.is_a?(LoopLookupError)
          # A loop source that IS defined but resolves to a non-list (or a
          # lookup term of the wrong type): real fails the task AT KEYWORD
          # FINALIZATION with its own [ERROR] block and a BARE registered
          # msg - no "Task failed: " prefix, no "Module failed." middle,
          # and no when: ever shields it (live-verified vs 2.19.11: a
          # defined-null `loop:` fails even behind `when: false`, round
          # 5410000). The typed block was emitted by prepare_loop_items;
          # ride the normal single-task failure pipeline.
          # exec_host rides along so the fatal line keeps the delegated
          # label (a loop-source failure still prints [host -> delegate],
          # CallbackBase.host_label reads the task keyword); the literal
          # "undefined" a loop-variable delegate_to: leniently renders to
          # before any item exists is dropped - real never templated
          # delegate_to there either.
          finish_single_task(task, host, loop_source_error_result(ex, task), vars_context: vars_context, exec_host: exec_host.name == "undefined" ? nil : exec_host)
          return
        end
        unless prepared.loop_error_chain_emitted
          # Real templates delegate_to: BEFORE any loop item exists, so when
          # the loop source itself cannot be evaluated the failure real
          # reports is the delegate_to: template's own (e.g. `'item' is
          # undefined`), not the loop-source error - issue #513,
          # githubixx.kubernetes_ca, live-verified vs 2.19. Re-resolve
          # strictly with `item` unbound; only a delegate template that
          # actually fails diverts to the delegate-failure shape, everything
          # else (delegate resolves fine, or an empty-delegate failure)
          # keeps the loop-error behaviour below.
          if task.delegate_to
            begin
              resolve_delegate_host(task, host, vars_context, shared: shared_sub, strict: true)
            rescue err : WhenEvaluationError
              unless err.is_a?(EmptyDelegateError)
                finish_delegate_template_failure(task, host, err, vars_context)
                return
              end
            end
          end
          # Same shape execute_task_once's own WhenEvaluationError rescue
          # uses for a when: failure - a real `failed: true` result flowing
          # through finish_single_task (register/notify/display/stats/halt,
          # ignore_errors: and all), recapping failed=1 (never reached the
          # loop, so never skipped=1 either) - matching Ansible's own
          # degrade-to-one-clean-failed-task behavior.
          ex = loop_render_failure_error(task, host, ex)
        end
        finish_single_task(task, host, loop_error_result(ex, task), vars_context: vars_context, exec_host: exec_host.name == "undefined" ? nil : exec_host)
        return
      end

      if prepared.item_render_skipped
        # Strict item templating failed but the task's own when: evaluates
        # False without `item` bound - Ansible evaluates the when:
        # before ever templating the loop list, so this is a plain skip
        # (live-verified: `when: false` + an undefined loop item prints
        # "skipping:" and counts skipped=1, never an error).
        @results[host.name]["skipped"] += 1
        puts Krikri::Oneline.skip_line(host.name).colorize(:cyan)
        register_skip_result(task, host)
        return
      end

      if loop_items = prepared.items
        begin
          execute_looped_task(task, host, vars_context, loop_items, exec_host, prepared.tagged_item_paths, prepared.payload_items)
        rescue ex : LoopLookupError
          # A lookup/filter/test PLUGIN failing inside a loop ITEM's own
          # template is real's _invoke_lookup failure, not a "Task failed:"
          # render error: the plugin's bare message, its typed [ERROR]
          # block (Origin: <unknown> for a legacy with_<lookup>: source)
          # and a fatal carrying that message alone (live-verified vs
          # 2.21.6 on Anthony25.kubernetes-ampache's with_items: over
          # lookup('template', 'configmap.yml.j2'), whose null
          # `kubernetes_ampache_config` makes indent fail). Same display
          # pipeline as the loop-source rescue above.
          emit_loop_source_error_block(task, ex)
          finish_single_task(task, host, loop_source_error_result(ex, task), vars_context: vars_context, exec_host: exec_host.name == "undefined" ? nil : exec_host)
          return
        rescue ex : WhenEvaluationError
          # A WhenEvaluationError escaping loop execution (e.g. a per-item
          # delegate_to: template failure) keeps the same degrade-to-one-
          # clean-failed-task shape as the loop-SOURCE resolution failure
          # above: one failed task, recapped failed=1, with register/
          # notify/halt/ignore_errors applied.
          err = loop_render_failure_error(task, host, ex)
          finish_single_task(task, host, loop_error_result(err, task), vars_context: vars_context, exec_host: exec_host.name == "undefined" ? nil : exec_host)
          return
        end
        return
      end

      # No check-mode gate here: real's attempt loop runs under --check too
      # (issue #1175, live-verified vs 2.21.6: adipriyantobpn.repo-remi's
      # yum task prints five FAILED - RETRYING lines and a fatal with the
      # attempts key in check mode, and a skipped check-mode result with an
      # until: that passes on its check-mode return registers attempts: 1).
      # A task with `retries:` and no `until:` is in an attempt loop as
      # well - ansible's condition then defaults to `not failed` - which
      # is also the shape the ignored-strategy retry fallback takes
      # (see #retry_plan).
      if plan = retry_plan(task, host, vars_context)
        execute_task_with_retries(task, host, vars_context, plan, exec_host)
        return
      end

      # Batching: if this task is part of a batch
      # group and batching applies to this host, its result comes from
      # (triggering, if not already done, then reading from) the group's
      # single shared SSH round trip instead of its own solo one -
      # everything downstream of getting a result is identical either
      # way.
      applies, batched_result = try_batched_result(task, host, vars_context, exec_host)
      if applies
        # A when:-skipped batch member returns {true, nil}: execute_batch_group
        # deferred its print and counter (defer_display/defer_stats) so the
        # group's skips aren't all emitted at once during batch-build; report
        # this member's skip here, in proper task order, exactly as the solo
        # path does via when_passes?.
        if batched_result.nil?
          print_batched_skip(task, host, vars_context)
          return
        end
        finish_single_task(task, host, batched_result, vars_context: vars_context)
        return
      end

      # Reached the plain single-execution path, so it will definitely be
      # used now: when_passes? and the param substitution inside
      # execute_task_once share this one instance.
      shared_sub ||= VarSubstitutor.new(vars: vars_context, host_name: host.name)

      # Real wraps each task's execution in a DeferredWarningContext
      # (executor/task_executor.py's _execute), so a deprecation raised
      # while it runs - an INJECT_FACTS_AS_VARS read templating the task's
      # own args - rides the result and displays after the module's own
      # warnings (issue #1138), not at read time. The window stays open
      # into finish_single_task: the result display flushes it at the
      # callback's deprecation point, and finish_single_task's early-output
      # branches (UNREACHABLE, plugin self-skip, adhoc) flush it before
      # their own lines, where real shows it too.
      ResultDisplay.begin_task_deprecation_capture
      begin
        result = execute_task_once(task, host, vars_context, exec_host: exec_host, shared: shared_sub)
        if result
          fact_host = (task.delegate_facts? && task.delegate_to) ? exec_host : host
          finish_single_task(task, host, result, fact_host, vars_context: vars_context, exec_host: exec_host)
        else
          # A nil result (when:-false / unavailable-module skip) printed its
          # skipping line inside when_passes?, whose own replay already
          # emptied the window - drop it here.
          ResultDisplay.flush_task_deprecation_capture_for_display
        end
      ensure
        # An exception escaping the execution still closes the window,
        # replaying its reads where they would have printed at read time;
        # on every reached path the display (or an early-output branch of
        # finish_single_task) already consumed the window, so this only
        # ever replays what nothing showed.
        ResultDisplay.flush_task_deprecation_capture_for_display
      end
    end

    # The task-failure shape a failed delegate_to: template produces
    # (live-verified vs 2.19, issues #661 and #513): the [ERROR] chain
    # with the caused-by Origin on the delegate_to: value, and a fatal
    # line whose `host -> target` label carries the raw delegate_to:
    # text. Shared by the pre-loop strict resolution and the loop-source
    # failure rescue, which both can surface this same shape.
    private def finish_delegate_template_failure(task : Task, host : Host, ex : WhenEvaluationError, vars_context : Hash(String, JSON::Any)) : Nil
      prefixed = ex.message.to_s.starts_with?("Task failed: ") ? ex.message.to_s : "Task failed: #{ex.message}"
      emit_delegate_error_chain(task, prefixed, host)
      label_host = Host.new(task.delegate_to.to_s, ENV["USER"]? || "root", 22)
      finish_single_task(task, host, loop_error_result(WhenEvaluationError.new(prefixed), task), vars_context: vars_context, exec_host: label_host)
    end

    # Resolve delegate_to: to the Host whose connection the module should
    # actually run against. Variables used to substitute a templated
    # delegate_to: value are still `host`'s own (Ansible doesn't
    # delegate variables, only the connection).
    #
    # strict: templates the delegate_to: value with module-arg strictness -
    # a genuinely undefined bare reference raises WhenEvaluationError (the
    # same clean task-failure channel the loop-resolution sites use)
    # instead of the old behavior of rendering the undefined value as the
    # literal string "undefined" and returning a Host literally named
    # "undefined" (aheimsbakk.restic_backup's "Destination - create
    # destination user": the subsequent plugin upload then died as an
    # unhandled "ssh: Could not resolve hostname undefined" exception that
    # aborted the whole run, where Ansible fails just the task with
    # "'restic_backup_destination_server' is undefined"). Deliberately
    # narrow: only a bare/chain reference is strict (substitute's own
    # strict: boundary) - compound expressions with filters keep the
    # lenient rendering, same as everywhere else.
    private def resolve_delegate_host(task : Task, host : Host, vars_context : Hash(String, JSON::Any), shared : VarSubstitutor? = nil, strict : Bool = false) : Host
      delegate_to = task.delegate_to
      return host unless delegate_to

      substitutor = shared || VarSubstitutor.new(vars: vars_context, host_name: host.name)
      target_name = begin
        # The delegate_to: VALUE is the templating operation in progress, so
        # anything its render reads reports that value token as its Origin:
        # real pins a fact read made while templating the delegate at
        # `delegate_to:`, which is where a looped task's
        # `{{ item.value.delegate_to }}` reporting a fact-valued item points
        # (entercloudsuite.ansible_cfssl's tasks/create_cert.yml:40:16,
        # issue #2438). Every delegate_to: render goes through this one
        # method, so the site is pushed here.
        VarSubstitutor.set_current_task_param(task.source_file, task.source_line, "delegate_to", delegate_to)
        begin
          substitutor.substitute(delegate_to, strict: strict)
        ensure
          VarSubstitutor.pop_current_task_param
        end
      rescue ex : UndefinedVariableError
        if strict
          # The RAW inner error text - callers add the "Task failed: "
          # prefix themselves and point the chain's caused-by Origin at
          # the delegate_to: value (live-verified vs 2.19.11, issue #661);
          # the old "The task includes an option with an undefined
          # variable." wrap was the module-args wording, which real does
          # not use here.
          raise WhenEvaluationError.new(ex.message)
        end
        raise ex
      rescue ex : Krikri::ExpressionFailure | VariableSubstitutor::FilterEngine::FilterFailureError
        raise WhenEvaluationError.new(ex.message) if strict
        # The lenient pre-loop probe cannot report: each item's own strict
        # resolution does.
        return host
      end

      # Ansible fails the task when delegate_to: templates to an empty
      # hostname, instead of handing an empty name to the connection
      # plugin. Only the strict (per-task / per-item) callers raise; the
      # lenient pre-loop resolution keeps returning the host as before.
      if strict && target_name.empty?
        raise EmptyDelegateError.new("Task failed: Empty hostname produced from delegate_to: \"#{delegate_to}\"")
      end

      if (inventory = @inventory) && !target_name.empty? && !(resolved = inventory.get_hosts(target_name)).empty?
        return resolved.first
      end

      fallback = Host.new(target_name, ENV["USER"]? || "root", 22)
      # Ansible's fallback for an unresolvable delegate name is a plain SSH
      # host (connection plugin defaults to smart->ssh, not to the origin
      # host's connection): a delegate not in inventory never inherits the
      # origin's ansible_connection=local, so `delegate_to:
      # some.invalid.name` from a local controller host really runs ssh
      # against the name and fails that task UNREACHABLE (issue #102) -
      # without the explicit "ssh" here, PluginManager.local_connection?'s
      # vars fallback re-inherited the origin's "local" and ran the task
      # on the controller.
      if target_name == "localhost" || target_name == "127.0.0.1"
        fallback.vars["ansible_connection"] = JSON::Any.new("local")
        # This fallback stands in for real's IMPLICIT localhost, which
        # carries ansible_python_interpreter = its own sys.executable
        # (`_create_implicit_localhost`): a task delegated to localhost
        # runs its module under the Python ansible itself runs under,
        # where libraries installed beside ansible live (boto3, issue
        # #1005). An inventory-defined localhost keeps its own vars.
        ControllerPython.apply_implicit_localhost_interpreter(fallback.vars)
      else
        fallback.vars["ansible_connection"] = JSON::Any.new("ssh")
      end
      fallback
    end

    # The vars a delegated task's actual dispatch (connection resolution,
    # upload/exec, wire config) must see: the delegated host's own
    # connection vars, not the origin host's context. build_vars_context
    # is built for the ORIGIN host - it injects ansible_host as the
    # origin's inventory name and merges the origin's inventory
    # connection vars - and ConnectionSettings.resolve tiers the passed
    # vars ABOVE the target host's own, so a delegated dispatch saw the
    # origin's ansible_host/ansible_port/ansible_user: delegating from
    # host A to inventory host B ssh'd back to A, and (issue #102) a
    # not-in-inventory delegate name inherited the origin's
    # ansible_connection=local outright and ran on the controller.
    # Ansible builds a delegated connection from the delegated host's
    # own vars, so the delegate's own values win here; ansible_host/
    # ansible_ssh_host are dropped outright when the delegate defines
    # none - the origin's injected value must never name the ssh target,
    # and ansible falls back to the delegate's own name. The effective
    # connection plugin follows real's current_connection rule: the
    # delegate's variable layers (play/task/extra vars, then the
    # delegate's own inventory var, never the origin's own inventory var)
    # outrank the task/block/play connection: keyword (with the -c
    # default), then ssh (issue #3590). Keys the delegate does not define
    # keep the origin context's value (unchanged behavior; only
    # ansible_host, which build_vars_context fabricates for every origin
    # host, and ansible_connection are dropped, so a task-level connection
    # var override on the delegated task itself still applies where
    # ansible's own task-vars tier would put it).
    private def delegated_dispatch_vars(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      dispatch = vars_context.dup
      dispatch.delete("ansible_host")
      dispatch.delete("ansible_ssh_host")
      exec_host.vars.each do |key, value|
        dispatch[key] = value if ConnectionSettings::CONNECTION_VAR_KEYS.includes?(key)
      end
      unless dispatch.has_key?("ansible_host") || dispatch.has_key?("ansible_ssh_host")
        dispatch["ansible_host"] = JSON::Any.new(exec_host.name)
      end
      dispatch["ansible_connection"] =
        JSON::Any.new(delegated_dispatch_connection(task, host, exec_host, vars_context))
      # Which Python runs the module is the DELEGATE's business in real
      # ansible - that is how `delegate_to: localhost` ends up under the
      # implicit localhost's own interpreter (issue #1005) - so the
      # delegate's interpreter keys replace the origin's. They are not
      # connection keys (CONNECTION_VAR_KEYS), hence this separate step.
      #
      # A delegate's values are HOST vars, though, and real ranks the
      # origin's play/block/task vars above them: a delegated task that
      # pins ansible_python_interpreter in its own `vars:`, in its block
      # or in the play runs under THAT interpreter (verified live against
      # ansible-core 2.21.6), while the origin host's own inventory value
      # never applies to the delegate at all. Both shapes reach this same
      # merged context, so the origin's raw inventory value is the tell:
      # anything else in the context outranks the delegate's host var.
      INTERPRETER_VAR_KEYS.each do |key|
        value = exec_host.vars[key]?
        next unless value
        existing = dispatch[key]?
        next if existing && existing != host.vars[key]?
        dispatch[key] = value
      end
      dispatch
    end

    # The persistent plugin daemon is one resident process per key, and it
    # serves one request at a time (plugin_daemon.cr's own serve loop).
    # That is safe only because a given key is touched by exactly one
    # fiber: the worker that plays that host. A `delegate_to:` task breaks
    # that premise - every played host's fiber connects to the SAME
    # delegate - so without a per-origin key the delegating hosts' tasks
    # take turns on one daemon instead of running in parallel the way
    # ansible runs them. The delegating host's own name therefore scopes
    # its daemon, exactly as it scopes its fiber.
    private def daemon_scope_for(host : Host, exec_host : Host) : String?
      exec_host.name == host.name ? nil : host.name
    end

    # The task failure a bad effective `ansible_shell_type` produces, or nil
    # when the connection can be built. Real resolves the type through its
    # shell plugin loader for EVERY connection (see ShellTypeSetting), so this
    # is transport-independent - only "sh" is something this engine can run.
    #
    # SSM is excluded deliberately: its own Windows gate
    # (SsmSettings#windows_target?) already refuses a powershell/cmd shell
    # with the documented AWS-SSM message, and a second, different failure
    # for the same setting would replace that message for no gain.
    private def shell_plugin_failure_message(dispatch_vars : Hash(String, JSON::Any)) : String?
      return nil if ConnectionTypes.ssm?(dispatch_vars["ansible_connection"]?.try(&.as_s?) || "")
      ShellTypeSetting.refusal_message(dispatch_vars["ansible_shell_type"]?)
    end

    # The vars that select the Python a module runs under (issue #1005):
    # ansible_python_interpreter when the host pins one, and the
    # interpreter discovery recorded in discovered_interpreter_python.
    private INTERPRETER_VAR_KEYS = ["ansible_python_interpreter", "discovered_interpreter_python"]

    # The `-> target` label for display sites that have no already-
    # resolved exec_host at hand (loop-source failure lines,
    # include_vars:' own controller-side display paths, block-skip loop
    # failures). Ansible's default callback stamps `host -> delegate` on
    # every ok/changed/fatal line of a delegated task straight from the
    # task keyword (CallbackBase.host_label), so the label exists even
    # where the engine never built a connection - a loop-source failure
    # or a failed_when:-suppressed include_vars: still prints it.
    # Resolved leniently: nil when the delegate cannot be resolved at
    # all (the plain host line, as before), and nil for the literal
    # "undefined" a looped task's delegate_to: renders to before the
    # loop variable is ever bound - a loop-source failure happens before
    # any item exists, so real never templated delegate_to there either.
    private def delegate_display_target(task : Task, host : Host, vars_context : Hash(String, JSON::Any)? = nil) : String?
      return nil unless task.delegate_to
      context = vars_context || begin
        build_vars_context(task, host)
      rescue
        return nil
      end
      delegate = begin
        resolve_delegate_host(task, host, context)
      rescue
        return nil
      end
      # An empty rendered name is labelled with the raw delegate_to: text, as
      # ansible's CallbackBase.host_label does (`fatal: [host -> {{ var }}]`).
      return task.delegate_to if delegate.name.empty?
      delegate != host && delegate.name != "undefined" ? delegate.name : nil
    end

    # Whether the task has any loop source at all - the same set
    # resolve_loop_items_or_raise's block covers. Only used to decide
    # WHERE delegate_to:'s strict-undefined check runs: a looped task may
    # legitimately template delegate_to: from the loop variable, which
    # only exists per item, so the check defers to the per-item
    # resolution site.
    private def task_has_loop_source?(task : Task) : Bool
      !!task.loop_kw.items || !!task.loop_kw.fileglob || !!task.loop_kw.file ||
        !!task.loop_kw.first_found || !!task.loop_kw.template || !!task.loop_kw.flattened ||
        !!task.loop_kw.nested_sources || !!task.loop_kw.together_sources || !!task.loop_kw.subelements_list || !!task.loop_kw.filetree
    end

    # Every loop form, for decisions that must treat a looped task as
    # looped no matter which source produced it. #task_has_loop? and
    # #task_has_loop_source? each miss one form the other lists (the
    # generic `with_<lookup>:` plugin and a deferred `with_dict:` source,
    # respectively), and the pre-upload probe must hand over ALL of them:
    # evaluating a looped task's `when:` item-less and then letting the
    # first item consume that verdict would skip it where ansible runs it.
    private def task_has_any_loop?(task : Task) : Bool
      task_has_loop?(task) || task_has_loop_source?(task) || !task.loop_kw.dict_terms.nil?
    end

    # run_once: on every host after the first, skip execution outright but
    # still copy over whatever the first host's run registered, so a later
    # task on this host referencing it doesn't see an undefined variable.
    private def copy_run_once_register(task : Task, host : Host) : Nil
      register_name = task.register
      return if register_name.nil? || register_name.empty?

      if value = @registered_vars[@run_once_elected[task]? || @hosts.first.name][register_name]?
        store_registered_var(host, register_name, value)
        @hv_generation += 1
      end
    end

    # Render *task*'s `name:` for the "TASK [...]" banner, lazily - only
    # builds a vars_context (the same expensive facts-merge #execute_task
    # itself pays for separately) when the name actually needs it, so a
    # literal (the overwhelming majority) task name costs nothing extra.
    #
    # Every banner print site used to print `task.name` raw, which only
    # ever reflected whatever narrow, early, per-var-source pass had
    # already substituted into it (include_tasks:'s include_vars:,
    # include_role:'s vars:) - anything sourced from a role's own
    # `vars/main.yml` (round 26/27's `__common_binary_basename`, itself a
    # templated vars-file entry) or from `ansible_facts`/registered vars
    # stayed literally `{{ ... }}` in the banner even though the task's
    # own body rendered correctly, since the body gets a full vars_context
    # at actual execution time and the banner never did. Rendering here,
    # right before print, gives the banner the same full context the body
    # itself is about to use - it's cosmetic-only (a mistake here can't
    # affect what actually runs), so best-effort: on any substitution
    # error, fall back to the raw unrendered name rather than raising.
    # ansible-core 2.21 labels EVERY conditional-expression failure with the
    # clause that raised it ("Task failed: A 'when' expression failed: <detail>",
    # live-captured vs 2.21.6; the same clause label rides the [ERROR] chain's
    # "caused by" stanza). 2.19 printed the detail alone.
    WHEN_EXPRESSION_FAILED_PREFIX = ConditionalEvaluator.conditional_clause_label("when") + ": "

    # The declaring position of a roles:/meta/main.yml `when:` clause this
    # task carries (Task#role_when_origins) - matched as the exact clause
    # (a task with no own when:, or a list-form one) or as the prefix of
    # the joined `(role) and (own)` string apply_role_when builds for a
    # scalar-own-when task. Ansible tags the clause value itself, so every
    # fact read it makes reports the DECLARING entry whatever task it was
    # merged onto (issue #1251: cmusei.fixbuf's dependency when: reading
    # ansible_os_family must print one block at its meta/main.yml Origin,
    # not one per dependency task).
    private def role_when_origin_for(task : Task, when_condition : String) : {String, Int32, Int32}?
      origins = task.role_when_origins
      return nil unless origins
      if pos = origins[when_condition]?
        return pos
      end
      origins.each do |clause, clause_pos|
        return clause_pos if when_condition.starts_with?("(#{clause}) and (")
      end
      nil
    end

    # The shared wording for a when: clause failure that surfaces as a
    # WhenEvaluationError: conditional_failure_detail picks the wording
    # class from the phase that failed (render vs expression), so the
    # braced-render and unbraced-evaluate rescues below cannot drift when
    # a failure class is added or reworded. *cause_text* carries a
    # plugin's separate cause link (TestPluginError's own cause_text,
    # FilterPluginError's cause_record) for the [ERROR] chain; nil for
    # the plain conditional failures.
    private def raise_when_evaluation_error(
      when_condition : String,
      ex : Exception,
      render_phase : Bool = false,
      template_origin : Bool = false,
      cause_text : String? = nil,
    ) : NoReturn
      cause_text ||= plugin_failure_cause(ex)
      raise WhenEvaluationError.new(
        "Task failed: #{WHEN_EXPRESSION_FAILED_PREFIX}#{ConditionalEvaluator.conditional_failure_detail(ex, when_condition, render_phase: render_phase, template_origin: template_origin)}",
        cause_text,
        detail_kind: WhenEvaluationError.detail_kind_for(ex) || WhenEvaluationError::DetailKind::Other,
        undefined_name: WhenEvaluationError.undefined_name_for(ex))
    end

    # The separate cause record a filter/test/lookup plugin failure carries
    # into a conditional chain: structured records win (comment's Origin
    # block, rekey_on_member's offending item), else the shared wrapper split
    # decides whether the detail is an underlying Python exception.
    private def plugin_failure_cause(ex : Exception) : String?
      case ex
      when Krikri::FilterPluginError
        ex.cause_record || PluginFailure.split_chain(ex.message.to_s)[1]
      when Krikri::TestPluginError
        ex.cause_record || ex.cause_text || PluginFailure.split_chain(ex.message.to_s)[1]
      when Krikri::FilterPluginTemplateError
        detail = PluginFailure.executed_filter_detail(ex.raw_message) || ex.raw_message.sub(/\Aline \d+: /, "")
        ex.cause_record || PluginFailure.split_chain(detail)[1]
      when Krikri::LookupPluginError
        ex.cause_record
      when VariableSubstitutor::FilterEngine::FilterFailureError
        PluginFailure.split_chain(ex.message.to_s)[1]
      end
    end

    private def evaluate_when(when_condition : String, vars_context : Hash(String, JSON::Any), host : Host, substitutor : VarSubstitutor? = nil, task : Task? = nil) : Bool
      LookupReplay.scope do |_|
        evaluate_when_unscoped(when_condition, vars_context, host, substitutor, task)
      end
    end

    private def evaluate_when_unscoped(when_condition : String, vars_context : Hash(String, JSON::Any), host : Host, substitutor : VarSubstitutor? = nil, task : Task? = nil) : Bool
      # Real refuses a conditional whose raw YAML value is neither a string
      # nor a bare boolean before it compiles or templates anything
      # (Conditional._check_conditional); a bare `true`/`false` is accepted
      # as the clause's own boolean. The parse records the other clauses'
      # texts (Task#non_string_when_clauses), so `when: 0` no longer runs as
      # the expression "0" and fails later with the strict
      # non-boolean-result wording (issue #2900).
      if task && task.non_string_when_clauses.try(&.includes?(when_condition))
        raise WhenEvaluationError.new("Task failed: #{WHEN_EXPRESSION_FAILED_PREFIX}#{ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE}", detail_kind: WhenEvaluationError::DetailKind::Other)
      end
      # Real strips every conditional before it looks at anything else, so
      # an empty (or whitespace-only) clause is the "broken conditional"
      # error rather than an expression - a when: LIST's bare `- ''` item
      # included, which is why RedHatOfficial.rhel7_stig's "Gather list of
      # packages" fails the task on real ansible and never reaches its
      # package_facts: call (issue #2171).
      if ConditionalEvaluator.empty_conditional?(when_condition)
        raise WhenEvaluationError.new("Task failed: #{WHEN_EXPRESSION_FAILED_PREFIX}#{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}", detail_kind: WhenEvaluationError::DetailKind::Other)
      end
      # Real's templating trust check refuses an `!unsafe`-tagged clause
      # before compiling or rendering it, so it never reaches the
      # delimiters deprecation or a conditional verdict (issue #2949).
      if ConditionalEvaluator.untrusted_conditional?("when", when_condition, vars_context)
        raise WhenEvaluationError.new("Task failed: #{WHEN_EXPRESSION_FAILED_PREFIX}#{ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE}", detail_kind: WhenEvaluationError::DetailKind::UntrustedExpression)
      end
      # Ansible compiles the raw conditional as an expression (no `{{ }}`
      # pre-render), so delimiters outside a string literal are its
      # "Template delimiters are not supported in expressions" syntax
      # error - and the error comes FIRST, before the all-template
      # deprecation below (live-verified vs 2.19.11: `when: 1 >= {{ 1 }}`
      # and `when: "{{ 1 }} == 1"` fatal straight to it with no warning;
      # a whole-template `when: "{{ x }}"` still only deprecates).
      # Checked before substitution, while the delimiters are still
      # visible (chriswayg.mailcow / rockandska.rabbitmq rounds had this
      # engine rendering them away and passing the task).
      if delimiter = ConditionalEvaluator.template_delimiter_error(when_condition)
        raise WhenEvaluationError.new("Task failed: #{WHEN_EXPRESSION_FAILED_PREFIX}#{delimiter}", detail_kind: WhenEvaluationError::DetailKind::Other)
      end
      if syntax = ConditionalEvaluator.compile_error(when_condition)
        raise WhenEvaluationError.new("Task failed: #{WHEN_EXPRESSION_FAILED_PREFIX}#{syntax}", detail_kind: WhenEvaluationError::DetailKind::Other)
      end
      # Ansible's conditional-as-template deprecation fires only after the
      # whole conditional templated (see
      # conditional_delimiters_deprecation_text): the render is where a
      # fact read in the clause deprecates, so its block comes first and
      # the delimiters one is emitted once the substitution below ran, and
      # before the evaluation itself (issue #1800).
      #
      # A BLOCK's when: is only PRE-evaluated here, while real evaluates it
      # on the block's CHILDREN - after the first child's banner, whose own
      # name templating deprecates first. Emitting it here jumped ahead of
      # those reads (ezamriy.epel, issue #2344), so the block is only
      # RECORDED and replayed by the skip path; a child evaluating the
      # inherited clause emits its own block below, Origin'd at the block's
      # own clause token.
      pending_delimiters_deprecation = nil
      if task
        # The play_hosts read deprecation raised while THIS clause evaluates
        # gets its Origin from the clause's own source position (issue #835:
        # bloxberg.corosync_pacemaker's import-line `when: >- ... play_hosts
        # [0] ...` warning pointed at tasks/auth/main.yml:7:9). An
        # import-merged clause carries the import line's when: VALUE token
        # position outright from the parse-time source map
        # (imported_when_origins, else inherited_when_origin); the task's own
        # when: falls back to the same forward "when:" key scan
        # param_value_origin performs for templated params, which also lands
        # on the value token (column 9 for a folded `>-`). Pushed as a STACK
        # site and popped in an ensure so nested evaluations (a lookup inside
        # the condition rendering its own template) restore the outer one.
        inherited_clause_pos = task.block_inherited_when.try { |inherited| inherited.origins.try { |origins| origins[when_condition]? } }
        exact_pos = inherited_clause_position(task, when_condition) || task.inherited_when_origin
        delimiters_text = conditional_delimiters_deprecation_text(task, when_condition, "when", vars_context,
          origin_pos: task.block? ? nil : inherited_clause_pos)
        if task.block?
          record_block_when_delimiters_deprecation(task, when_condition, delimiters_text)
        else
          pending_delimiters_deprecation = delimiters_text
        end
        maybe_fact_alias_defined_deprecation(task, when_condition, vars_context)
        maybe_tagged_value_read_deprecation(task, when_condition, vars_context)
        # A BLOCK's when: is only ever pre-evaluated here (to decide
        # whether the block runs at all); ansible evaluates it on the
        # block's CHILDREN, so the deprecation a fact-alias read raises
        # belongs after each child's own banner. Registering the clause
        # text only for the children's own evaluations (the block's
        # inherited condition reaches them) keeps the warning where real
        # prints it - the block's skip path emits it separately, after
        # the first child's banner (print_skipped_tasks).
        site_text = task.block? ? nil : when_condition
        # The one compile decision for this clause (see
        # VarSubstitutor#current_when_clause_uncompilable?): a name nothing
        # implements fails the template before real resolves a variable, so
        # neither this clause's short-circuit pre-pass below nor a fact the
        # doomed render touches may print an INJECT_FACTS_AS_VARS block
        # (issue #1967, issue #2399).
        uncompilable_clause = ConditionalEvaluator.uncompilable_clause?(when_condition, vars_context)
        if exact_pos
          VarSubstitutor.set_current_when_site(exact_pos[0], exact_pos[1], exact_pos[2], site_text, uncompilable_clause)
        else
          VarSubstitutor.set_current_when_site(task.source_file, task.source_line, 0, site_text, uncompilable_clause)
        end
      end
      begin
        sub = substitutor || VarSubstitutor.new(vars: vars_context, host_name: host.name)
        begin
          substituted_condition = if ConditionalEvaluator.render_embedded_constants?(when_condition)
                                    sub.substitute(when_condition)
                                  else
                                    when_condition
                                  end
        rescue ex : VariableSubstitutor::FilterEngine::FilterFailureError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | PlusMinusOperandError | Krikri::PipeLookupError | Krikri::FirstFoundLookupError | Krikri::PythonLookupRunner::LookupError | Krikri::LookupPluginError | UndefinedVariableError | RenderExpressionError
          # A filter that RAN and failed mid-render (first/last on an empty
          # sequence) is a conditional-evaluation failure in real, not the
          # "Syntax error in template:" wording an unresolvable FILTER NAME
          # gets below (live-probed vs 2.19.11: braced `when: "{{ [] | first
          # == 'y' }}"` fails "Task failed: Error while evaluating
          # conditional: No first item, sequence was empty."). A role-local
          # filter's own failure keeps the plugin wording real prints for it
          # (live-probed same session, both when: forms).
          #
          # The `{{ }}`-wrapped `when:` form compiles its filter/test names
          # during the RENDER (substitute), before the unbraced form's own
          # compile gate below ever runs. Real fails the task there with
          # the rendered-template wording, "Syntax error in template: No
          # filter named 'x'." (live-verified vs 2.19.11, issue #335) -
          # NOT the "Syntax error in expression" wording the unbraced
          # form's gate produces. Unrescued, the raise escaped substitute
          # itself and crashed the whole run instead of failing one task.
          #
          # The `{{ }}`-wrapped form is a TEMPLATE render, and real words an
          # operand TypeError that kills one "Error rendering template:
          # <msg>" - not the unbraced form's "Error rendering expression:"
          # (live-verified vs 2.21.6: `when: "{{ [1] + 'x' }}"` reports
          # template, `when: "[1] + 'x'"` expression). A genuinely undefined
          # NAME inside the braces stays the conditional wording
          # (`when: "{{ missing + 1 }}"` -> "Error while evaluating
          # conditional: 'missing' is undefined").
          raise_when_evaluation_error(when_condition, ex, render_phase: true)
        rescue ex : Krikri::FilterPluginError
          raise_when_evaluation_error(when_condition, ex, render_phase: true,
            cause_text: plugin_failure_cause(ex))
        rescue ex : Krikri::FilterPluginTemplateError
          detail = PluginFailure.executed_filter_detail(ex.raw_message) || ex.raw_message.sub(/\Aline \d+: /, "")
          converted = Krikri::FilterPluginError.new(detail, ex.cause_text, plugin_failure_cause(ex))
          raise_when_evaluation_error(when_condition, converted, render_phase: true,
            cause_text: plugin_failure_cause(ex))
        rescue ex : Krikri::TestPluginError
          # A TEST plugin's runtime failure while RENDERING an all-template
          # clause is the same conditional-evaluation failure class as the
          # unbraced form's (the twin rescue around the evaluate call below
          # already covers that one): real runs the whole `{{ ... }}` when:
          # through its template engine, so the version test's own
          # validation error comes back worded exactly as there
          # (live-verified vs 2.21.6 on `when: "{{ reg.stdout is
          # version('8.0', '<') }}"` over a check-mode-skipped register,
          # whose stdout is empty). Unrescued, the raise escaped substitute
          # and crashed the whole run when the task was at the top level,
          # and inside an include_tasks: file it degraded into a per-task
          # "Failed to load included tasks: ..." failure (ctorgalson.vim,
          # issue #2392).
          raise_when_evaluation_error(when_condition, ex, render_phase: true,
            cause_text: plugin_failure_cause(ex))
        end

        # Real re-runs the empty check on an all-template clause's render
        # result (_strip_conditional_handle_empty after the template call),
        # so `when: "{{ empty_var }}"` - and a `{# #}`-only clause, which
        # renders to nothing - is the same broken-conditional error as a
        # literally empty clause. Any other clause keeps its text through
        # substitute, so this can only fire where real raises too.
        if ConditionalEvaluator.empty_conditional?(substituted_condition)
          raise WhenEvaluationError.new("Task failed: #{WHEN_EXPRESSION_FAILED_PREFIX}#{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}", detail_kind: WhenEvaluationError::DetailKind::Other)
        end

        # ansible resolves every name the clause's Jinja expression mentions
        # before evaluating its operators, so a top-level fact in an arm a
        # false first operand short-circuits still prints its
        # INJECT_FACTS_AS_VARS block (issue #1225). A whole `is defined`
        # test is already covered by maybe_fact_alias_defined_deprecation,
        # whose Origin must win.
        #
        # Those reads happen only once the clause COMPILES, which the when
        # site pushed above already records: emit_fact_deprecation silences
        # every read of an uncompilable clause through that one gate
        # (VarSubstitutor#current_when_clause_uncompilable? - jinja2 resolves
        # filter/test names while compiling, so a clause naming one nothing
        # implements, dotstrap.sensible's `when: ansible_user_shell |
        # match(...)` or azavea.scala's `| version_compare(...)`, fails with
        # the Syntax error before a single name is resolved and real prints
        # no block; issues #1967, #2399, live-verified on 2.21.6).
        unless ConditionalEvaluator.whole_condition_is_defined_test?(when_condition)
          VarSubstitutor.emit_condition_fact_deprecations(substituted_condition, vars_context,
            VariableSubstitutor::JinjaVarResolver.new(vars_context, sub))
        end
        emit_conditional_delimiters_deprecation(pending_delimiters_deprecation)

        begin
          # A whole-`{{ }}` clause is a TEMPLATE in real, rendered under
          # its strict undefined environment: a name that bottoms out
          # missing fails there naming THAT name. The lenient span render
          # above instead hands back the "undefined" sentinel string,
          # which the expression evaluation below would blame on a
          # variable literally named `undefined` (issue #2902). The strict
          # probe names the real miss; when it declines because the span
          # merely RENDERS TO the trusted text "undefined" (a defined
          # value, `default('undefined')`), the sentinel is
          # indistinguishable from real's rendered string and the
          # re-evaluation below is what real does with it.
          ConditionalEvaluator.raise_templated_undefined_condition(when_condition, substituted_condition, vars_context)
          # strict: true - a task `when:` must end in a real boolean on
          # ansible-core 2.19 (see ConditionalEvaluator#evaluate_truthiness);
          # ANSIBLE_ALLOW_BROKEN_CONDITIONALS relaxes it there and here.
          ConditionalEvaluator.evaluate(substituted_condition, vars_context, strict: true, raise_undefined: true)
        rescue ex : ConditionalEvaluator::ConditionalBooleanError
          # A non-boolean `when:` result gets Ansible's own "Task
          # failed: " prefix, not this method's generic conditional-eval
          # wrapper - verified against ansible-core 2.19.12's exact fatal
          # msg for `when: network_interfaces is defined and network_
          # interfaces` with the var defaulting to `[]` (adfinis-sygroup.
          # network, round 84003): "Task failed: Conditional result (False)
          # was derived from value of type 'list' ... Conditionals must
          # have a boolean result." Only the non-bool-result error class
          # gets this prefix; an undefined reference keeps the familiar
          # "Error while evaluating conditional: " shape (assert:'s own
          # identical split lives in assert_action_plugin.cr).
          raise_when_evaluation_error(when_condition, ex)
        rescue ex : RenderExpressionError | ConditionalEvaluator::OrderingTypeError | VariableSubstitutor::FilterEngine::FilterFailureError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError
          # RenderExpressionError: a Python list-method's runtime failure
          # ("'z' is not in list") or a string-container `in` TypeError -
          # real words it "Error rendering expression: <msg>" with the
          # plain prefix and no conditional wrapper (issue #1423, issue
          # #3229).
          #
          # OrderingTypeError: a str-vs-number ordering comparison
          # ('10' >= 1) - Python's TypeError is an expression render
          # failure in ansible too, framed the same way as the list-method
          # one above (issue #219).
          #
          # FilterFailureError: same split as the braced-render rescue
          # above - a filter that ran and failed is conditional-evaluation
          # wording for a bare runtime failure (first/last on an empty
          # sequence, live-probed vs 2.19.11 unbraced), the plugin's own
          # message for a raising role-local filter (live-probed same
          # session) - never the "Syntax error in expression:" wording an
          # unresolvable FILTER NAME gets below.
          #
          # UnknownFilterError/UnknownTestError: a compile-time-rejected
          # filter/test name gets Ansible's own "Syntax error in
          # expression: " wording - Jinja's compiler rejects the name when
          # it COMPILES the template, a different failure class from a
          # runtime conditional-evaluation problem (live-verified vs
          # 2.19.11: `when: x|version_compare(...)` and `when: x is list`
          # both fatal "Task failed: Syntax error in expression: No
          # filter/test named '...'.", found via adarnimrod.apache's
          # assert: version_compare preflight). The delimiter sentence
          # rides along whenever the RAW clause carries one (see
          # ConditionalEvaluator.expression_syntax_error).
          raise_when_evaluation_error(when_condition, ex)
        rescue ex : Krikri::FilterPluginError
          # A FILTER plugin's runtime failure (e.g. length on None) - real
          # prints its wrapper message with the plain "Task failed: " prefix
          # and NO "Error while evaluating conditional: " (live-verified
          # against 2.19.11 for the mandatory twin). A cause whose exception
          # carried an `obj` rides along as an extra chain record; every
          # other filter cause ends the chain at the wrapper (issue #2487).
          raise_when_evaluation_error(when_condition, ex,
            cause_text: plugin_failure_cause(ex))
        rescue ex : Krikri::TestPluginError
          # A TEST plugin's runtime failure (the version test's own
          # validation errors: unknown kwargs, strict/version_type
          # conflicts, invalid operators/types, "Version comparison
          # failed: ...") - same framing as the filter case, real prints
          # "The test plugin '...' failed: ..." with the plain "Task
          # failed: " prefix and no conditional wrapper (live-verified
          # against 2.19.11 for the kwargs matrix, round 5210000
          # follow-up: bodsch.icingaweb2's strict=True).
          raise_when_evaluation_error(when_condition, ex,
            cause_text: plugin_failure_cause(ex))
        rescue ex
          # An operand TypeError that killed a VARIABLE's own value - reached
          # because the clause read it - is a failed TEMPLATE render in real,
          # not a conditional-evaluation failure: ansible-core 2.21.6 words
          # the task "A 'when' expression failed: Error rendering template:
          # can only concatenate list (not "UndefinedMarker") to list" and
          # points the caused-by Origin at the FAILING VALUE's declaration
          # (issue #1822, inofix.yapkg's `when: yapkg_names is iterable` over
          # `yapkg_names: '{{ yapkg__names | list + yapkg_list... }}'` ->
          # vars/main.yml:12:14, not the when: token). The same TypeError in
          # the clause's OWN expression has no failing value to blame and
          # keeps the expression wording real prints for the unbraced form
          # (`when: "[1] + 'x'"` -> "Error rendering expression: ...",
          # live-verified same session). The scan only runs on this error
          # path, and only for the operand-type message shape.
          detail = ex.message.to_s
          template_origin = !!(task && host && PlusMinusOperandError.operand_type_message?(detail) &&
                               value_failure_var_origin(task, detail, reachable_from: when_condition, host: host))
          raise_when_evaluation_error(when_condition, ex, template_origin: template_origin)
        ensure
          VarSubstitutor.pop_current_when_site if task
        end
      end
    end

    # A when: LIST is Ansible's own sequence of INDEPENDENT
    # conditionals, each one type-checked for a boolean result separately
    # (live-verified against 2.19.4: `when: [str_var, bool_var]` fails
    # with "Conditional result ... was derived from value of type 'str'"
    # while the equivalent single-string `when: str_var and bool_var`
    # passes - Python's `and` returns the last operand, so only the whole
    # expression's result is type-checked there). The " and "-joined
    # `when_condition` string loses exactly that per-item boundary - the
    # joined expression's result is the LAST clause's value, so a truthy
    # string in an earlier clause was silently accepted
    # (crazikpl.logging's round 400022). Evaluating the retained per-item
    # list (Task#when_condition_list) through the same strict path, in
    # order with early exit on the first false, restores it.
    private def evaluate_when_items(task : Task, vars_context : Hash(String, JSON::Any), host : Host, substitutor : VarSubstitutor? = nil) : Bool
      @last_false_condition = nil
      @last_failed_when_clause = nil
      if items = task.when_condition_list
        items.each do |item|
          begin
            passed = evaluate_when(item, vars_context, host, substitutor, task)
          rescue ex : WhenEvaluationError
            # Real type-checks each clause of a when: LIST (and of a merged
            # import_tasks: when:) for a boolean result INDEPENDENTLY, so the
            # strict failure belongs to ONE clause and the following
            # decorate_conditional_value_origin call must label THAT clause's
            # tested value - the joined task.when_condition string here would
            # point at the when: token instead of the value's defining site
            # (issue #325: an import when-gated on the package manager wrapping
            # a child `when: packages_accept` empty role default labels
            # defaults/main.yml:3:18 in real, not the child task's when:).
            @last_failed_when_clause = item
            raise ex
          end
          unless passed
            @last_false_condition = item
            return false
          end
        end
        true
      else
        condition = task.when_condition.as(String)
        begin
          passed = evaluate_when(condition, vars_context, host, substitutor, task)
        rescue ex : WhenEvaluationError
          @last_failed_when_clause = condition
          raise ex
        end
        @last_false_condition = condition unless passed
        passed
      end
    end

    # Shared by all five loop-resolution call sites (execute_task,
    # execute_include_vars, execute_include_tasks, execute_include_role,
    # execute_handler_internal): resolves the loop source via the block,
    # and decides skip-vs-fail when that source turns out to be
    # genuinely undefined.
    #
    # Order matters and is live-verified (round174 differential matrix
    # against ansible-core 2.19.12, plus buluma.mount's own assert.yml):
    # Ansible consults the task's OWN when: before treating an
    # undefined loop source as fatal.
    #
    #   when: false            + undefined loop -> skip  (scenario 7)
    #   when: item.x is defined + undefined loop -> skip  (`item` is
    #                             unbound, so `is defined` is false)
    #   no when:               + undefined loop -> FAIL  (scenario 1/1b)
    #
    # Note the middle case is why this must NOT be a pre-gate that
    # bails out whenever the condition mentions the loop variable: those
    # conditions are exactly the ones Ansible still evaluates (with
    # `item` unbound) to decide the task is skippable. It equally must
    # not pre-empt a loop that resolves FINE - a normal defined loop with
    # `when: item.enabled` is evaluated per item downstream, untouched by
    # any of this, because this method only consults when: after the
    # resolution has actually raised.
    #
    # Returning nil on the skip path deliberately hands the task to the
    # ordinary non-looped route, where the EXISTING when_passes? call
    # skips it with correct "skipping:" output and skipped=1 accounting -
    # no separate skip bookkeeping needed here.
    #
    # A genuine failure surfaces as one WhenEvaluationError through the
    # same rescue/swallow_when_error/when_error_result/finish_single_task
    # plumbing as when: failures, so every raising loop resolver gets a
    # working rescue. (Canonical statement of this rule:
    # resolve_loop_items_or_raise in executor_loops.cr.)
    private def when_passes?(task : Task, vars_context : Hash(String, JSON::Any), host : Host, item_label : String? = nil, shared : VarSubstitutor? = nil, defer_stats : Bool = false, defer_display : Bool = false, item : JSON::Any? = nil, defer_unavailable_module : Bool = false) : Bool
      # The eager pre-upload probe may already have evaluated this exact
      # clause for this host (issue #1745): consume its verdict instead
      # of running the clause - and any side-effectful lookup in it - a
      # second time.
      if verdict = take_probe_when_verdict(task, host)
        return apply_probe_when_verdict(task, host, verdict, vars_context, item_label,
          defer_stats, defer_display, item)
      end

      # Ansible evaluates a non-looped task's `when:` BEFORE it ever
      # attempts to resolve the task's module - so a `when:` that itself
      # raises (an undefined variable, a bad attribute access) is a fatal
      # conditional error even when that same task's module is ALSO
      # unimplemented (round 900000-900999: lukapetrovic-git.azure_ad_app,
      # CyVerse-Ansible.rabbitmq_vhost - ansible-playbook rc=2
      # "Error while evaluating conditional: '...' is undefined", krikri
      # silently skipped). The old code short-circuited an
      # unavailable-module task straight to the skip below without ever
      # evaluating its when:, turning that real fatal into a silent skip.
      # So evaluate strictly here, exactly like the available-module path:
      # a raise propagates to the call site's existing WhenEvaluationError
      # rescue and becomes a real failed task; a clean false takes the
      # normal skip below WITHOUT registering the module (Ansible
      # never reaches module resolution for a when:-false task); only a
      # truthy condition - or no when: at all - counts as genuinely
      # reached for the end-of-run exit-4 accounting.
      #
      # EXCEPT: an unavailable module with a role-private `library/
      # <name>.py` source CAN run - the arbitrary-Python-module runner
      # (PythonModuleRunner) executes it on the target with the target's
      # own python3 - so such a task falls through to normal conditional
      # evaluation and dispatch instead of the skip (Ansible runs
      # these as ordinary Python; the previous unconditional skip
      # diverged on every role leaning on its own library/, seen
      # repeatedly benchmarking linux-system-roles).
      if task.unavailable_module && python_module_source_for(task).nil?
        if task.when_condition.nil? || evaluate_when_items(task, vars_context, host, shared)
          # Ansible finalizes a task's args AFTER its when: evaluates and
          # BEFORE it ever resolves the module - so a genuinely-reached
          # unavailable module must not skip yet when the caller still
          # finalizes args (the solo path passes defer_unavailable_module):
          # an undefined variable in the args is a "Finalization of task
          # args ... failed" fatal there, not a silent skip (round 5210000:
          # centralpayment.rhel-subscription's community.general.
          # redhat_subscription with an undefined redhat_password - krikri
          # skipped, ansible failed the task). Callers that never finalize
          # (batch groups, block includes) keep the in-place skip.
          #
          # The reachable_unavailable_modules registration is CONDITIONAL on
          # the caller now (round 5460184, CiscoUcs.ucs): a deferring caller
          # finalizes args before any module resolution, so its registration
          # moved into execute_task_once after finalization succeeds - a
          # task whose args fail on an undefined variable never reached the
          # module (real's own finalization precedes module resolution and
          # rc is the task failure's 2). An in-place caller (batch groups,
          # block includes - shapes that never finalize here) still counts
          # at its skip.
          register_unavailable_module(task, vars_context) unless defer_unavailable_module
          return true if defer_unavailable_module
        end
      else
        return true unless task.when_condition

        return true if evaluate_when_items(task, vars_context, host, shared)
      end

      # Real templates a skipped task's no_log: too, and any core
      # deprecation that templating raises prints before the skipping
      # line - a bare skip that never resolves no_log would hide it
      # (real: `no_log: "{{ '' | bool }}"` under when: false). Loop items
      # are excluded: perform_skip already resolves their no_log.
      if item_label.nil? && task.no_log_expr && !defer_display
        resolve_task_no_log(task, vars_context)
      end
      perform_skip(task, host, item_label, defer_stats, defer_display, item, vars_context)
      false
    end

    # The skip bookkeeping when_passes? performs for a task whose when:
    # didn't pass (or whose module is unavailable and the caller didn't
    # defer): bump the skipped counter (unless deferred), print the
    # skipping line (unless deferred), register the skipped result.
    # Extracted verbatim from when_passes?'s old bottom half so the
    # deferred unavailable-module skip in execute_task_once performs the
    # identical bookkeeping after arg finalization.
    private def perform_skip(task : Task, host : Host, item_label : String?, defer_stats : Bool, defer_display : Bool, item : JSON::Any?, vars_context : Hash(String, JSON::Any)? = nil) : Nil
      # defer_stats: loop items and batch members pass this to only skip
      # the *counter* bump (aggregation happens once at the task level).
      # It does NOT suppress the print: loop items must still print their
      # per-item `skipping: [host] => (item=x)` line.
      unless defer_stats
        @results[host.name]["skipped"] += 1
      end

      # defer_display: additionally suppress the print, used by batch
      # members. execute_batch_group evaluates every member's when: while
      # building the group's single SSH round trip - printing each "skipping:"
      # there would emit all the group's skips at once, under the first
      # member's banner, instead of each under its own. The member's skip
      # print is deferred and emitted by execute_task when it consumes the
      # nil (skipped) result from the batch cache, in proper task order.

      # A when:-skipped task's register carries the controller deprecations
      # its clause raised, like any other result (live-verified vs 2.21.6,
      # issue #1351) - snapshotted here, before the replay below empties
      # the window. A batch member's register is built during the group's
      # build (its blocks live in the build capture instead), so it keeps
      # none.
      skip_deprecations = ResultDisplay.pending_result_deprecations

      unless defer_display
        # Real shows NOTHING for this result - not even the task's own
        # captured deprecations, which its callback drops with the result -
        # when exporting the skip to the callback raises (see
        # #skipped_result_callback_dropped?). The recap still counts it, so
        # only the display goes. The skip's real vars_context must ride along:
        # the probe renders the raw no_log:, and the minimal fallback context
        # would turn a defined bool variable into None and emit a spurious
        # deprecation (issue #3220).
        if skipped_result_callback_dropped?(task, item_level: !item_label.nil?, vars_context: vars_context)
          register_skip_result(task, host, deprecations: skip_deprecations)
          return
        end
        # free/host_pinned's lazily-printed banner (see run_task_batch's
        # own deferral): a skipped meta: task is the one meta shape with a
        # result line, so real prints the banner - and, at -vv, the task
        # path - above it (live-verified vs ansible-core 2.21.6).
        if free_strategy? && task.meta?
          # The lazy banner is printed only when the task name the
          # callback last rendered changes - i.e. once per task - so a
          # second host's skip line under the same meta: task repeats no
          # banner (live-verified vs ansible-core 2.21.6: two hosts of a
          # when:-false clear_facts show ONE banner, two skipping lines).
          seen_banner = (@meta_banner_hosts[task] ||= Set(String).new)
          if seen_banner.empty?
            seen_banner << host.name
            Krikri::OutputBanner.banner("#{task_banner_kind} [#{render_task_display_label(task, host)}]")
            print_task_path(task)
          end
        end
        # A solo skip's own fact reads (the clause itself, templated no_log:)
        # print before the skipping line - real displays the captured blocks
        # with the skipped result, ahead of it. Batch members (defer_display)
        # keep theirs in the build capture, emitted at consumption.
        ResultDisplay.replay_open_task_deprecation_capture
        # Ansible only adds the `=> (item=...)` suffix when a loop item exists;
        # with no loop it prints a bare `skipping: [host]` even under no_log
        # (there is no item to censor), while loop items print the censored
        # item because the item can itself be the secret.
        skip_no_log = skipped_no_log?(task, vars_context)
        shown = item_label ? (skipped_loop_item_censored_label(task, vars_context) || item_label) : nil
        suffix = shown ? " => (item=#{shown}) " : ""
        if Krikri::Oneline.enabled?
          # A plain skip renders the bare `host | SKIPPED` line; a loop
          # item's skip line is not rendered at all - the loop finisher's
          # single aggregate line carries the skipped items.
          puts "#{host.name} | SKIPPED".colorize(:cyan) unless item_label
        elsif task.module_name == Task::META_MODULE
          # A meta: whose when: was evaluated here follows real's own meta
          # rules: the actions that reject a when: outright print NO
          # skipping line at all, the rest print the meta-shaped dump.
          unless meta_ignores_when?(task)
            # Real's own order inside _execute_meta: this host's banner
            # (for the actions it dispatches per host), then the META: vv
            # line carrying the skip_reason, then the skipped callback's
            # line (issue #2633).
            emit_meta_repeat_banner(task, host)
            if shape = meta_skip_shape(task, host)
              emit_meta_annotation(shape[1])
            end
            meta_dump = skip_no_log ? Krikri::ResultDisplay.no_log_censored_suffix(false) : meta_skip_dump(task, host)
            puts "skipping: [#{host.name}]#{meta_dump}".colorize(:cyan)
          end
        else
          # Same module-keyed -v dump rule the skipped-block printer uses
          # (see skipped_line_suffix_for): a debug: skip's dump is just
          # {false_condition[, item]}, every other module's is the full
          # cleaned skip result (live-verified vs 2.19.11). Identical
          # output at the default verbosity (both shapes are empty there).
          dump_suffix = if skip_no_log
                          Krikri::ResultDisplay.no_log_censored_suffix(debug_module?(task) ? nil : false)
                        elsif debug_module?(task)
                          Krikri::ResultDisplay.skip_line_suffix(task.when_condition, item)
                        else
                          Krikri::ResultDisplay.skip_result_suffix(Krikri::ResultDisplay.skipped_result_dump(task.when_condition), item, loop_var_for(task, host.name))
                        end
          puts "skipping: [#{host.name}]#{suffix}#{dump_suffix}".colorize(:cyan)
        end
      end
      register_skip_result(task, host, deprecations: skip_deprecations)
    end

    # Builds the `failed: true` result shape a raised when: evaluation
    # produces, matching Ansible's own "Task failed: Error while
    # evaluating conditional: ..." - for callers (execute_task_once,
    # execute_looped_task_batched) whose return value flows through the
    # normal result pipeline (finish_single_task/finish_looped_task),
    # which already knows how to apply stats/register/halt/ignore_errors:
    # correctly for a real failed result, so building one here instead of
    # hand-rolling that bookkeeping a second time keeps it consistent
    # with every other failure path.
    #
    # `changed: false` IS present - live-verified against ansible-core
    # 2.19.11: a `when:`-raising task with register: gives a registered
    # var carrying changed=false+failed=true+msg. But the FATAL line for
    # a task-level when:/loop-source failure is MODULE-KEYED (round
    # 5310002 follow-up): real 2.19.11 dumps ONLY the msg
    # ("{"msg": "Task failed: ..."}") for a debug: task (live-verified
    # with and without register: and ignore_errors:, the shape round
    # 84003 pinned), while every other module class keeps
    # "changed": false (live sweep over set_fact/file/command/fail/
    # assert/shell/copy/lineinfile/pause/setup/stat/ping/add_host/
    # group_by/include_role/include_tasks/wait_for). The msg-only marker
    # used to be stamped unconditionally here - right for debug, wrong
    # everywhere else - so a failing set_fact now rides WITHOUT it and
    # the generic dump keeps changed (ResultDisplay still strips
    # failed/_ansible_*), while a registered var keeps the full
    # changed+failed+msg shape either way (register strips the marker
    # with every other _ansible_* key).
    # *pre_keyword_failure* marks a result raised before the task's
    # keywords were post-validated (`when:`/loop-source evaluation), where
    # ansible refuses to honour a templated ignore_errors: - see
    # Task#ignore_errors_before_keyword_templating? and
    # resolve_failure_ignore_errors below.
    private def when_error_result(ex : WhenEvaluationError, task : Task? = nil, host : Host? = nil, loop_item : JSON::Any? = nil, loop_index : Int32? = nil, clause_key : String = "when", clause_raw : String? = nil, pre_keyword_failure : Bool = false) : JSON::Any
      # A loop-source typing/lookup failure keeps real's own shape: the
      # bare msg (no "Task failed:" prefix), the module-keyed dump, and
      # the emit_task_error_block suppression marker - see
      # loop_source_error_result's comment (round 5410000).
      return loop_source_error_result(ex, task) if ex.is_a?(LoopTypeError) || ex.is_a?(LoopLookupError)
      msg = ex.message || "Error while evaluating conditional"
      # The loop bindings let a `when: item.<key>` failure carry the
      # failing ITEM's own origin in the msg (ansible's lineage labels
      # the tested item field's defining site, not the task's when:) -
      # each failing loop item's dump differs, like real's.
      msg = decorate_conditional_value_origin(task, msg, host, clause_key: clause_key, clause_raw: clause_raw, loop_item: loop_item, loop_index: loop_index) if task
      fields = {"changed" => false, "failed" => true, "msg" => msg}
      # A filter/test plugin's own cause rides along for the [ERROR]
      # block's extra record (see WhenEvaluationError#cause_text).
      if cause = ex.cause_text
        fields["_ansible_conditional_cause"] = cause
      end
      fields["_ansible_task_error_msg_only"] = true if task && debug_module?(task)
      # A conditional-EVALUATION failure's [ERROR] chain was already
      # emitted by emit_when_error_chain on the catch site - the marker
      # (like loop_error_result's) keeps ResultDisplay's generic failure
      # block from printing a second, differently-shaped one. Var-render
      # failures stay unmarked: their pre-existing display shape IS the
      # generic path's.
      fields["_ansible_when_error_emitted"] = true if conditional_evaluation_failure?(msg)
      fields["_ansible_pre_keyword_failure"] = true if pre_keyword_failure
      JSON.parse(fields.to_json)
    end

    # A loop-source / loop-item templating failure's result: the same
    # task-level shape as when_error_result, plus a marker telling
    # ResultDisplay the [ERROR] chain block was already printed by
    # emit_loop_error_chain (its shape - "Task failed." + the value's own
    # defining Origin - is not what the generic failure display builds).
    # These all raise before keyword post-validation (ansible resolves the
    # loop source and delegate_to ahead of it), so the result is marked
    # pre_keyword_failure.
    private def loop_error_result(ex : WhenEvaluationError, task : Task? = nil) : JSON::Any
      result = when_error_result(ex, task, pre_keyword_failure: true)
      hash = result.as_h.dup
      hash["_ansible_loop_error_emitted"] = JSON::Any.new(true)
      JSON.parse(hash.to_json)
    end

    # Whether *result* is a failure raised before the task's keywords were
    # post-validated (`when:`/loop-source evaluation).
    private def pre_keyword_failure_result?(result : JSON::Any) : Bool
      Krikri.pre_keyword_failure_result?(result)
    end

    # The ignore_errors: decision for a FAILED *result* being booked. A
    # failure ansible books without honouring the keyword - raised before
    # keyword post-validation, or a keyword post-validation that failed
    # (issue #2471) - only honours a literal boolean ignore_errors: (an
    # ansible rule - see Task#ignore_errors_before_keyword_templating?);
    # everything else resolves the (possibly templated) keyword as before.
    private def resolve_failure_ignore_errors(task : Task, result : JSON::Any?, vars_context : Hash(String, JSON::Any)? = nil, host : Host? = nil) : Bool
      return task.ignore_errors_before_keyword_templating? if result && Krikri.unresolved_ignore_errors_result?(result)
      resolve_task_ignore_errors(task, vars_context, host)
    end

    # For a `when_passes?` call site with no real per-item result
    # pipeline to flow a `WhenEvaluationError` through (a bare `meta:`
    # check, an `include_vars:` solo check, a mixed-task batch group
    # member) - replicates exactly what `when_passes?` itself used to do
    # inline before it started raising instead: stats/halt/register/
    # print, respecting `ignore_errors:` the same way `ResultDisplay.
    # update_stats` treats an ignored failure everywhere else (ok+=1 AND
    # ignored+=1, not failed+=1, host not halted - verified directly
    # against a ansible-playbook run: `ignore_errors: true` on a
    # when:-raising task prints "...ignoring" and continues with `ok=2
    # ... ignored=1`, exit 0). Always returns `false`, the same "don't
    # run this task" signal every caller already treats a when:-skip as.
    #
    # *pre_keyword* (default, and true for every when:/loop-source raise)
    # applies the pre-post-validation ignore_errors: rule instead - see
    # Task#ignore_errors_before_keyword_templating?. The krikri-only
    # "Failed to render task vars" callers pass false: that failure has no
    # ansible counterpart to match.
    private def swallow_when_error(task : Task, host : Host, ex : WhenEvaluationError, item_label : String? = nil, defer_stats : Bool = false, defer_display : Bool = false, emit_chain_for_item : Bool = false, loop_item : JSON::Any? = nil, pre_keyword : Bool = true) : Bool
      msg = decorate_conditional_value_origin(task, ex.message || "Error while evaluating conditional", host)
      ignore_errors = if pre_keyword
                        task.ignore_errors_before_keyword_templating?
                      else
                        resolve_task_ignore_errors(task, host: host)
                      end
      # A delegated task's fatal/failed lines carry the `-> delegate`
      # label even when the failure happened before any result pipeline
      # ran (CallbackBase.host_label reads the task keyword) - real
      # prints `fatal: [host -> delegate]`, not `fatal: [host]`.
      delegate_target = delegate_display_target(task, host)
      host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
      unless defer_stats
        if ignore_errors
          @results[host.name]["ok"] += 1
          @results[host.name]["ignored"] += 1
        else
          @results[host.name]["failed"] += 1
        end
      end
      book_failure_halt(host) unless ignore_errors
      suffix = item_label ? " => (item=#{item_label})" : ""
      # A loop-source typing/lookup failure rides this no-result-pipeline
      # path (include_tasks:/include_role:'s own loop funnel): real's
      # block + fatal are distinct - the [ERROR] block from
      # emit_loop_source_error_block and a dump carrying the BARE msg (no
      # "Task failed:" prefix), not the chain shape (live-verified vs
      # 2.19.11, round 5410000). The dump's changed key is module-keyed
      # exactly as on the result-pipeline path (see
      # loop_source_error_result): every module but debug: carries
      # "changed": false (live-verified vs 2.21.6, issue #987), debug:
      # dumps the msg alone.
      if ex.is_a?(LoopTypeError) || ex.is_a?(LoopLookupError)
        unless defer_display
          if Krikri::Oneline.enabled?
            # The oneline callback's failed shape for the no-result
            # pipeline path: the synthesized-exception line plus the
            # FAILED! dump (same payload the fatal line carries).
            payload = debug_module?(task) ? {"msg" => msg} : {"changed" => false, "msg" => msg}
            puts Krikri::Oneline.exception_line("(traceback unavailable)").colorize(:red)
            puts "#{host.name} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse(payload.to_json))}".colorize(:red)
          else
            emit_loop_source_error_block(task, ex)
            if debug_module?(task)
              puts "fatal: [#{host_label}]#{suffix}: FAILED! => {\"msg\": #{msg.to_json}}".colorize(:red)
            else
              puts "fatal: [#{host_label}]#{suffix}: FAILED! => {\"changed\": false, \"msg\": #{msg.to_json}}".colorize(:red)
            end
            puts "...ignoring".colorize(:red) if ignore_errors
          end
          register_name = task.register
          unless register_name.nil? || register_name.empty?
            register_result(host, register_name, JSON.parse({
              "failed" => true,
              "msg"    => msg,
            }.to_json))
          end
        end
        # Same "ran" credit as the below pipeline: a loop-source failure
        # booked a failed result for this host.
        mark_role_dep_ran(task, host)
        return false
      end
      unless defer_display
        # A when:-failure is recorded before ansible post-validates no_log:,
        # so a `no_log:` templating to omit makes real's callback die
        # exporting the result: neither the [ERROR] chain, the FAILED! line
        # nor the "...ignoring" suffix prints - only the export failure's
        # dispatch warning (live-verified vs 2.21.6, issue #2378). The
        # oneline callback's own line is a different shape and stays.
        # Decided on the same minimal-fallback vars the skip path uses (see
        # #skipped_result_callback_dropped?): this funnel holds no live vars.
        dropped = item_label.nil? && !Krikri::Oneline.enabled? &&
                  no_log_renders_omit?(task)
        # no_log is a task-level security control: the conditional's
        # error text embeds the rendered condition, which can quote
        # variable values the task asked to keep out of the output.
        # Ansible stamps _ansible_no_log onto these action failures and
        # shows the censored JSON - mirror that shape here.
        if dropped
          Krikri::ResultDisplay.emit_callback_dispatch_failure("v2_runner_on_failed")
        elsif Krikri::Oneline.enabled?
          # A looped task's per-item when-failure prints nothing here -
          # the loop's aggregate line carries it.
          unless item_label
            if resolve_task_no_log(task, build_vars_context(task, host))
              puts "#{host.name} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse({"censored" => "the output has been hidden due to the fact that 'no_log: true' was specified for this result"}.to_json))}".colorize(:red)
            else
              display_msg = msg.starts_with?("Task failed: ") ? msg : "Task failed: #{msg}"
              payload = debug_module?(task) ? {"msg" => display_msg} : {"changed" => false, "msg" => display_msg}
              puts Krikri::Oneline.exception_line("(traceback unavailable)").colorize(:red)
              puts "#{host.name} | FAILED! => #{ResultDisplay.dump_oneline_json(JSON.parse(payload.to_json))}".colorize(:red)
            end
          end
        elsif resolve_task_no_log(task, build_vars_context(task, host))
          suffix = item_label ? " => (item=(censored due to no_log))" : ""
          puts %(fatal: [#{host_label}]#{suffix}: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result"}).colorize(:red)
        elsif conditional_evaluation_failure?(msg)
          # ansible-core 2.19.11 (live-captured): a conditional-
          # evaluation failure prints a two-level [ERROR] chain block on
          # stdout BEFORE the fatal line, and the fatal line itself is the
          # result JSON {"changed": false, "msg": "Task failed: ..."} - the
          # error message prefixed with "Task failed: " - not the bare
          # message. A looped task's per-item failure lines use Ansible's
          # loop-failure shape instead of the solo fatal: one
          # (`failed: [host] (item=N) => {...}` - item BEFORE the =>),
          # with the chain printed once per task, before the items.
          # A looped include_tasks' caller opts in per item
          # (emit_chain_for_item) so the chain lands once, before the
          # FIRST failing item's line - ansible prints the block before
          # the per-item lines even for a looped include (issue #627);
          # include_role's looped per-item shape keeps its existing
          # no-chain display.
          if item_label
            if emit_chain_for_item && @item_when_chain_emitted.add?({task.object_id, host.name})
              emit_when_error_chain(task, msg, host, cause_text: ex.cause_text)
            end
          else
            emit_when_error_chain(task, msg, host, cause_text: ex.cause_text)
          end
          display_msg = msg.starts_with?("Task failed: ") ? msg : "Task failed: #{msg}"
          if item_label
            # Ansible's loop-item failed dump carries the loop bindings
            # (ansible_loop_var + the item under the loop var's name) for
            # a looped include_tasks too - live-verified 2.19.11:
            # {"ansible_loop_var": "loop_repository", "changed": false,
            # "loop_repository": {...}, "msg": "Task failed: ..."} (issue
            # #627). A looped plain module task's when:-failed dump does
            # NOT carry them, so this stays keyed on the include path's
            # own opt-in (loop_item), not on item_label alone.
            if loop_item && (loop_var_name = loop_var_name_for(task, host.name))
              dump = {
                "ansible_loop_var" => JSON::Any.new(loop_var_name),
                "changed"          => JSON::Any.new(false),
                "msg"              => JSON::Any.new(display_msg),
              } of String => JSON::Any
              # Real's result export drops a null item, keeping only the
              # loop-var name.
              dump[loop_var_name] = loop_item unless loop_item.raw.nil?
              puts "failed: [#{host_label}] (item=#{item_label}) => #{ResultDisplay.python_json_dump(JSON::Any.new(dump))}".colorize(:red)
            else
              puts "failed: [#{host_label}] (item=#{item_label}) => {\"changed\": false, \"msg\": #{display_msg.to_json}}".colorize(:red)
            end
          elsif debug_module?(task)
            # Task-level conditional failures on a debug: dump the msg
            # alone - real 2.19.11 shows {"msg": "Task failed: ..."} with
            # no changed key (live-verified; see when_error_result).
            puts "fatal: [#{host_label}]: FAILED! => {\"msg\": #{display_msg.to_json}}".colorize(:red)
          else
            # Every other module class keeps changed: false in the same
            # dump (live-verified, module-keyed; see when_error_result).
            puts "fatal: [#{host_label}]: FAILED! => {\"changed\": false, \"msg\": #{display_msg.to_json}}".colorize(:red)
          end
        else
          puts "fatal: [#{host_label}]#{suffix}: FAILED! => #{msg}".colorize(:red)
        end
        puts "...ignoring".colorize(:red) if ignore_errors && !Krikri::Oneline.enabled? && !dropped
      end
      register_name = task.register
      unless register_name.nil? || register_name.empty?
        # Same changed-carrying shape as when_error_result: Ansible's
        # registered var for a conditional-evaluation failure carries
        # changed=false+failed=true+msg (live-verified, ansible-core
        # 2.19.11).
        register_result(host, register_name, JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => msg,
        }.to_json))
      end
      # A conditional-evaluation failure booked a real result (failed, or
      # ok+ignored behind ignore_errors:) - it counts as "ran" for the
      # per-host dependency dedup the same way any non-skipped result
      # does (issue #320).
      mark_role_dep_ran(task, host)
      false
    end

    # A skipped task's own register: still gets set (to a `changed:
    # false, skipped: true` result, matching Ansible) rather than
    # left holding whatever a previous task/loop iteration happened to
    # register under the same name. Without this, dev-sec os_hardening's
    # `register: mountpoint` / `when: mountpoint.changed` pair (each
    # include_tasks loop iteration reusing the same register name) leaks
    # a *prior* iteration's real "changed" result into a later iteration
    # whose own task was skipped, wrongly running the dependent task.
    private def print_batched_skip(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      @results[host.name]["skipped"] += 1
      # The same export crash the solo path's perform_skip drops the print
      # for (see #skipped_result_callback_dropped?): a batch member's skip is
      # decided before ansible post-validates no_log:, so real's callback
      # dies on the omit sentinel it stored and prints only the dispatch
      # failure warning - live-verified vs 2.21.6, issue #2378, where the
      # role's four skipped `no_log: "{{ x | default(omit) }}"` tasks each
      # printed a "skipping:" line real's transcript does not carry.
      return if skipped_result_callback_dropped?(task, item_level: false, vars_context: vars_context)
      if skipped_no_log?(task, vars_context)
        puts Krikri::Oneline.skip_line(host.name, Krikri::ResultDisplay.no_log_censored_suffix(debug_module?(task) ? nil : false)).colorize(:cyan)
      else
        puts Krikri::Oneline.skip_line(host.name, Krikri::ResultDisplay.skip_line_suffix(task.when_condition)).colorize(:cyan)
      end
    end

    # Populates @task_group for *tasks* (a flat task list - a play's own
    # top-level tasks, or one block's/rescue's/always's nested list) the
    # first time it's seen, via TaskBatcher.plan. No-op if batching is
    # disabled or this exact list has already been planned.
    private def try_batched_result(task : Task, host : Host, vars_context : Hash(String, JSON::Any), exec_host : Host) : {Bool, JSON::Any?}
      return {false, nil} unless @batching_enabled
      return {false, nil} unless exec_host == host
      return {false, nil} if PluginManager.local_connection?(exec_host, vars_context, context_first: true)
      # An unresolvable connection type must take the solo path, where
      # execute_task_once's own check fails the task like Ansible -
      # the batch script would silently SSH instead. A resolvable plugin
      # this engine cannot execute does too: its task must fail, not run
      # over the batch script's SSH transport.
      return {false, nil} if (conn_type = vars_context["ansible_connection"]?.try(&.as_s?)) &&
                             (PluginManager.connection_plugin_not_found?(conn_type, PluginManager.playbook_dir_from(vars_context)) ||
                             PluginManager.connection_plugin_unsupported?(conn_type, PluginManager.playbook_dir_from(vars_context)))
      # A templated action:/local_action: resolves its Ansible module only
      # inside execute_task_once; the batch script path has no such
      # resolution (and breaks_run? below only keeps the task out of
      # NEIGHBORS' groups - it would still batch as its own size-1
      # group), so it always takes the solo path.
      return {false, nil} if task.templated_action
      # fetch:/wait_for_connection: must run on the controller (see
      # TaskBatcher.runs_on_the_controller? for the remote-step hazard).
      # breaks_run? keeps them out of a remote group, but their own size-1
      # group would still be emitted as a remote step here - so the runner
      # sends them solo too, where execute_task_once dispatches them
      # controller-side via PluginManager's own controller-only path.
      return {false, nil} if PluginManager.controller_only?(task.module_name)

      group = @task_group[task]?
      return {false, nil} unless group

      cache = (@batch_cache[host.name] ||= Hash(Task, {JSON::Any?, Hash(String, JSON::Any)}).new)

      # "Has this group already run on this host?" is tracked separately
      # from the cache's *contents*, precisely so consumed entries can be
      # evicted below. Keying the trigger check off `cache.has_key?
      # (group.first)` (as it used to) would make evicting group.first
      # cause the next member of the same group to re-run the entire
      # remote script - re-executing real side effects.
      group_key = {host.name, group.object_id}
      unless @batch_groups_run.includes?(group_key)
        @batch_groups_run << group_key
        # `task` is the group's trigger - its vars_context was already
        # built by the caller (execute_task), so hand it over instead of
        # having execute_batch_group build an identical one again.
        execute_batch_group(group, host, task, vars_context)
      end

      # Consumed exactly once per (task, host), so the entry is removed as
      # it is read. Each entry retains a full copy of that task's variable
      # context (~3.9 kB in a realistic run); nothing used to remove them,
      # so a play held N_tasks x N_hosts contexts alive until the whole
      # TaskExecutor was dropped - tens of MB for a large play under the
      # very --forks fan-out that makes big inventories attractive.
      #
      # Safe against the other reader: execute_task reads this same
      # entry's vars_context (index 1) *before* it calls into here, so by
      # the time the result (index 0) is read the context is no longer
      # needed. A member with no entry at all (the script halted before
      # reaching it) still yields nil, exactly as `cache[task]?` did.
      result = cache.delete(task).try(&.[0])
      # The when:-raise chain shape below must be known before the captured
      # output is emitted: its held deprecations print before the chain
      # block, where real's exception rendering follows the deprecations.
      chain_failure_msg = result && result["failed"]?.try(&.as_bool?) == true ? result["msg"]?.try(&.as_s?) : nil
      # The marker when_error_result stamps on a conditional failure, not
      # the wording: a template action plugin that crashed during step
      # preparation carries a msg starting with the same "Syntax error in
      # template:" text a braced `when:` gets, and the wording check made
      # this path print the conditional chain for it - a whole extra
      # [ERROR] block ahead of the crash block's own (issue #1997,
      # dev-sec.ssh-hardening's quoted `#jinja2: trim_blocks:` header).
      chain_needed = chain_failure_msg.is_a?(String) && result.try(&.["_ansible_when_error_emitted"]?).try(&.as_bool?) == true
      # ...unless the member's no_log: rendered to omit: real's callback dies
      # exporting that result, so neither the chain, its held deprecations
      # nor the fatal line reach the console - only the export failure's
      # dispatch warning, which the result's own display prints (see
      # ResultDisplay.mark_callback_export_dropped, issue #2378).
      chain_needed = false if chain_needed && result && Krikri::ResultDisplay.callback_export_dropped?(result)
      # Same "when the task is reached, not at batch-build time" rule for
      # the output captured during when: evaluation and step preparation
      # (issue #489's warnings, issue #979's read deprecations): the
      # consumed entry's text prints here, under this task's own banner
      # just before its result display; entries for never-reached tasks are
      # never printed.
      #
      # Issue #1138: real's callback displays a task's deprecations AFTER
      # every warning its result carries, so a member whose result will be
      # displayed prints only the plain warning text here and hands the
      # held deprecation blocks to the display point
      # (defer_captured_deprecations_for_display); a skipped member (nil
      # result, no display) keeps the full order - its blocks print before
      # its own skipping line.
      if host_warnings = @batch_captured_warnings[host.name]?
        if captured = host_warnings.delete(task)
          if result
            captured.emit_warnings_only
            if chain_needed
              captured.pending_deprecations.each { |pending| ResultDisplay.replay_deprecation(pending) }
            else
              ResultDisplay.defer_captured_deprecations_for_display(captured.pending_deprecations)
            end
          else
            captured.emit
          end
        end
        @batch_captured_warnings.delete(host.name) if host_warnings.empty?
      end
      # A when: that raised while the group was being built was cached
      # without its [ERROR] chain: ansible prints that block just before the
      # task's fatal line, so it is emitted here, when the task is reached,
      # not at batch-build time (which would precede earlier members' output).
      if chain_needed
        emit_when_error_chain(task, chain_failure_msg.to_s, host, cause_text: result.try(&.["_ansible_conditional_cause"]?).try(&.as_s?))
      end
      {true, result}
    end

    # Builds and runs the single SSH round trip for *group* against
    # *host*, populating @batch_cache[host.name] for every member that
    # either got a real result or was when:-skipped. A member that never
    # ran at all (the script halted at an earlier member, or an earlier
    # member's own action-plugin - e.g. template: - failed before any
    # remote call was even needed) gets NO cache entry; that's fine
    # because the failing member's own result (which DOES get a real
    # entry) sets @halted_hosts once the task-major loop processes it via
    # finish_single_task, and the loop's existing `next if
    # @halted_hosts.includes?(...)` guard then naturally skips ever
    # looking the later members up at all.
    #
    # Deliberately does none of the "did this task succeed/fail" side
    # effects itself (no register:/notify:/stats/display/halt) - those
    # all still happen exactly once, lazily, when the task-major loop
    # reaches each member and consumes it from the cache via
    # finish_single_task, in the same order it always has. This method's
    # only job is to fill the cache.
    private def execute_batch_group(
      group : Array(Task),
      host : Host,
      trigger_task : Task? = nil,
      trigger_vars_context : Hash(String, JSON::Any)? = nil,
    )
      cache = (@batch_cache[host.name] ||= Hash(Task, {JSON::Any?, Hash(String, JSON::Any)}).new)

      steps = [] of BatchScript::Step
      step_vars = [] of Hash(String, JSON::Any)
      # The group's result-time work in TASK order - a step's interpretation
      # and a deferred argspec-violation discovery stamp
      # (see defer_interpreter_discovery_stamp) interleave exactly as the
      # members run: real decides each violation's stamp after the members
      # before it have either persisted discovery (a clean run) or left it
      # pending (a failure, #2684). Entries: {nil, task} for a deferred
      # stamp, {step index, task} for a step.
      result_order = [] of {Int32?, Task}
      halted = false
      # The connection settings the first BatchScript step resolved to -
      # every later step must match it or the group cannot share one SSH
      # round trip (a batch script is ONE connection: user/port/key/
      # password/args differences would silently run later members over
      # the FIRST member's connection).
      first_step_conn : ConnectionSettings? = nil
      # Registers this run's earlier members define. A member whose own YAML
      # text never names one can still depend on it - see
      # TaskBatcher.reaches_register_through_vars? - so the boundary
      # `plan` drew is re-measured here, where the member's variables are in
      # hand.
      group_registers = Set(String).new
      # Index of the first member that cannot share this round trip: its
      # args (or one of its keywords) would be finalized against variables a
      # member of this run has not written yet, or its effective connection
      # fingerprint differs from the shared round trip's (which must then
      # stop before it, or the member would run ahead of the members before
      # it - see the fingerprint-mismatch branch below).
      deferred_at : Int32? = nil

      group.each_with_index do |task, group_index|
        break if halted

        # Initialised so the capture block below can fill them in and an
        # aborted member (an unknown filter in its vars:) never reads the
        # placeholders.
        vars_context = Hash(String, JSON::Any).new
        member_substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
        # Batch-build looks at every member up front - its vars: block, its
        # when:, its action preparation (a template: renders on the
        # controller) - so anything that emits stderr does it here, ahead of
        # the members that really run: issue #489's authorized_key
        # jinja-constant warning, an INJECT_FACTS_AS_VARS or play_hosts read
        # in a later member's when: or template (issue #979), and a filter,
        # test or lookup plugin file's import deprecation (issue #1565).
        # Real only emits when the task is actually reached, so capture the
        # whole window and let try_batched_result emit it when it consumes
        # the task; a member a halt keeps from ever being reached never
        # emits, and its held-back deprecation does not spend the run's
        # per-origin dedupe either.
        member_state = :run
        outcome = nil
        captured = ResultDisplay.capture_stderr do
          vars_context = if task == trigger_task && (reused = trigger_vars_context)
                           reused
                         else
                           begin
                             build_vars_context(task, host)
                           rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
                             # Same degrade-to-one-clean-failed-task shape as
                             # execute_task's own build_vars_context rescue: the
                             # member's own vars: block used an unknown filter,
                             # Ansible fails just that task with "No filter
                             # named 'X'." - cache the failed result so the
                             # consumer reports it instead of the process
                             # crashing out of execute_batch_group entirely.
                             cache[task] = {when_error_result(WhenEvaluationError.new(ex.message || "Failed to render task vars"), task, host), Hash(String, JSON::Any).new}
                             # This member is a hard failure, so Ansible's play stops
                             # here: later members must not join the round trip (see
                             # the when-rescue below for the issue #649 shape). No
                             # vars_context exists to resolve a templated
                             # ignore_errors: against - the parse-time value stands.
                             halted = true unless task.ignore_errors_kw.value?
                             next
                           end
                         end

          # Same sharing as the solo path: when: and the step preparation
          # both read this member's identical vars_context.
          member_substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)

          # Checked before the when: and the arg finalization below, since
          # BOTH of them would render against vars this member's own run
          # has not produced yet.
          if TaskBatcher.reaches_register_through_vars?(task, vars_context, group_registers)
            deferred_at = group_index
            next
          end

          # ansible post-validates the play context - which carries this
          # member's own or its parent block's become_user: - BEFORE it
          # evaluates that member's when: (execute_task_once's identical
          # pre-render), so a role default templating that keyword prints
          # its deprecation block ahead of the clause's own. Batch-build
          # is the only path that evaluated when: first, and it is the
          # one a real host's run takes (issue #1427). become: is part of
          # the same pre-conditional pass (execute_task_once's identical
          # pre-render), rendered first because PlayContext declares it
          # ahead of become_user: (issue #1845).
          pre_become_flag_done, pre_become_flag_error, pre_become_user, pre_become_user_done, pre_become_user_error =
            pre_render_become_keywords(task, host, vars_context, member_substitutor)
          begin
            # defer_stats + defer_display: a when:-skipped batch member has
            # its skipped counter AND its "skipping:" print both deferred -
            # the counter aggregates at the task level, and the print is
            # emitted by execute_task when it consumes this nil from the
            # cache, so each group member's skip prints under its own banner
            # rather than all at once here during batch-build.
            member_state = :skip unless when_passes?(task, vars_context, host, shared: member_substitutor, defer_stats: true, defer_display: true)
          rescue ex : WhenEvaluationError
            # Marked with the live vars in hand, like the solo raise: a
            # no_log: that really renders to omit makes real's callback die
            # exporting this failure, so only its dispatch warning prints
            # (see ResultDisplay.mark_callback_export).
            member_result = Krikri::ResultDisplay.mark_callback_export(
              when_error_result(ex, task, host, pre_keyword_failure: true),
              no_log_renders_omit?(task, vars_context))
            cache[task] = {member_result, vars_context}
            # A member whose when: RAISED is a failed task, not a skipped
            # one, and Ansible aborts the play at it - so the group's
            # remaining members must never reach the target. Without this
            # the round trip still dispatched them: tumf.docker-compose's
            # `when: ver|failed` (issue #649) failed the Remove Old Version
            # task, yet the group's next member - Install Docker Compose's
            # get_url - ran anyway and left a real docker-compose binary on
            # the host, so krikri's warm phase stat-ed a file ansible's warm
            # phase never created (skipping vs ok). The solo path gets this
            # for free: finish_single_task halts the host before the
            # consumer reaches later tasks, while a batch build executes
            # every member it adds.
            halted = true unless task.ignore_errors_before_keyword_templating?
            member_state = :when_raised
          end
          if member_state == :run
            outcome = prepare_batch_step(task, host, vars_context, shared: member_substitutor,
              pre_become_flag_done: pre_become_flag_done, pre_become_flag_error: pre_become_flag_error,
              pre_become_user: pre_become_user, pre_become_user_done: pre_become_user_done,
              pre_become_user_error: pre_become_user_error)
          end
        end
        # The deferred member leaves this run unprepared: its captured text
        # belongs to the round trip that will really prepare it, and
        # nothing may be cached for it here.
        break if deferred_at

        (@batch_captured_warnings[host.name] ||= Hash(Task, ResultDisplay::CapturedStderr).new)[task] = captured unless captured.empty?

        # Registered before the member's own result is judged: ansible
        # defines the name even for a when:-skipped or failed task.
        if (registered = task.register) && !registered.empty?
          group_registers << registered
        end

        if member_state == :when_raised
          next
        elsif member_state == :skip
          cache[task] = {nil, vars_context}
          next
        end

        case step_outcome = outcome
        when JSON::Any
          cache[task] = {step_outcome, vars_context}
          result_order << {nil, task} if deferred_discovery_stamp?(step_outcome)
          failed = step_outcome["failed"]?.try(&.as_bool) || false
          halted = true if failed && !resolve_failure_ignore_errors(task, step_outcome, vars_context)
        when BatchScript::Step
          member_conn = ConnectionSettings.resolve(host, vars_context)
          if first = first_step_conn
            if member_conn.fingerprint != first.fingerprint
              if task == trigger_task
                # The consumer reads THIS member's result the moment this
                # call returns, so a re-queued run would come too late - the
                # trigger keeps the solo path. This is the exotic shape where
                # the consumer reached a mid-group member before the group's
                # own first member; its out-of-order run is the pre-existing
                # behaviour there and is left alone.
                #
                # A member whose effective connection differs from the
                # group's first step cannot share the round trip: run it
                # through the exact solo path instead (execute_task_once
                # applies changed_when:/failed_when: like the batch path
                # does after interpretation), and cache its result here -
                # the task-major consumer reads this cache either way.
                # Its when: was already checked above and passed; the
                # re-check inside execute_task_once re-passes on identical
                # vars without any counter effect.
                if result = execute_task_once(task, host, vars_context, shared: member_substitutor)
                  cache[task] = {result, vars_context}
                  # Mirror the JSON::Any branch's halting: a failed (and not
                  # ignored) detour member stops later members of the group
                  # exactly as a failed batch step would have.
                  failed = result["failed"]?.try(&.as_bool) || false
                  halted = true if failed && !resolve_failure_ignore_errors(task, result, vars_context)
                else
                  cache[task] = {nil, vars_context}
                end
                next
              end
              # A member whose effective connection differs from the group's
              # first step cannot share the round trip - and it must not run
              # out of order either. Running it solo HERE (at batch-build
              # time) put it ahead of every earlier member's own step, whose
              # round trip had not run yet, and ahead of an earlier member's
              # deferred argspec-violation stamp (see
              # defer_interpreter_discovery_stamp): real runs members in task
              # order, so a clean early run of THIS member persisted
              # interpreter discovery and made an earlier member's pending
              # stamp print the plain shape where real stamps it (and made
              # this member itself stamp where an earlier clean member's run
              # had already persisted - real prints plain). Treat it exactly
              # like the register-deferral above: stop this run here and
              # re-queue the member with the rest of the tail as their own
              # group, which the task-major loop runs when it reaches them -
              # by then the members above have run and left behind exactly
              # the discovery state real would have. The re-queued member
              # anchors the new group's connection, so its own neighbors
              # with the same fingerprint still share one round trip, and a
              # failing member halts the host through the ordinary consumer
              # path (no cache entry, @halted_hosts guard).
              deferred_at = group_index
              # This member's captured window belongs to its re-queued run's
              # own build - drop the stored copy, which that build re-captures
              # exactly as the register-deferral path drops its own.
              if host_warnings = @batch_captured_warnings[host.name]?
                host_warnings.delete(task)
                @batch_captured_warnings.delete(host.name) if host_warnings.empty?
              end
              break
            end
          else
            first_step_conn = member_conn
          end
          steps << step_outcome
          step_vars << vars_context
          result_order << {steps.size - 1, task}
        end
      end

      # The deferred member (a register-deferred or fingerprint-split one)
      # and everything after it get their own grouping,
      # which the task-major loop then runs when it reaches them - by then
      # the members above have been consumed, so their registers are in the
      # host's vars and the deferred member renders exactly as ansible
      # renders it. A one-member tail is left ungrouped so it takes the
      # ordinary one-at-a-time path (a size-1 batch run is not a shape the
      # planner ever produces).
      if (deferred = deferred_at) && !halted
        tail = group[deferred..]
        if tail.size < 2
          @task_group.delete(tail.first)
        else
          tail.each { |member| @task_group[member] = tail }
        end
      end

      step_results = if steps.empty?
                       # All the group's members produced controller-side
                       # results (a deferred stamp still needs its position,
                       # so the walk below runs even with no round trip).
                       Hash(Int32, JSON::Any).new
                     else
                       run_batch_steps(host, ConnectionSettings.resolve(host, step_vars.first), steps, vars: step_vars.first)
                     end

      result_order.each do |step_index, task|
        if step_index
          next unless interpreted = step_results[step_index]?

          vars_context = step_vars[step_index]
          # Same invocation.module_args attach the non-batched path does inside
          # execute_task_once - a batched task's REGISTERED result needs the
          # block exactly as much as a solo one (Turgon37.ssh_server reads
          # `item.invocation.module_args.creates` out of registered results),
          # and it silently didn't exist here: pre-strict templates read it as
          # an undefined value, 2.19-parity strictness fails the task on it.
          interpreted = attach_batch_step_invocation(task, steps[step_index], interpreted, InvocationInjection.enabled?(vars_context))
          interpreted = shape_script_result(task, interpreted)
          interpreted = stamp_interpreter_discovery(task, host, host, vars_context, interpreted)
          cache[task] = {apply_batch_build_changed_failed_when(task, interpreted, vars_context, host), vars_context}
        else
          cached = cache[task]?
          next unless cached && (violation = cached[0])
          vars_context = cached[1]
          # Batched members never carry delegate_to: (TaskBatcher forces
          # them solo), so this resolves to the host itself - resolved
          # anyway so the stamp stays honest if that ever changes, the
          # exec host execute_task_once's identical hook gets from its
          # caller.
          exec_host = resolve_delegate_host(task, host, vars_context)
          cache[task] = {apply_deferred_discovery_stamp(task, host, exec_host, vars_context, violation), vars_context}
        end
      end
    end

    # Shared "run this batch in one remote round trip and give back the
    # per-step results" middle, used by both execute_batch_group (mixed
    # tasks) and execute_looped_task's batched path (iterations of one
    # task) - the two callers differ only in how they produce *steps*.
    #
    # Results are keyed by index into *steps*, and an absent index means
    # that step NEVER RAN (an earlier one failed and stopped the batch).
    # Both transports below honour that identically, and both apply the
    # same fail-fast rule, so which one ran a group is not observable.
    #
    # Perf item 3: batching and the daemon
    # used to be mutually exclusive per task - a batched group always
    # went out as a fresh ssh + bash + base64 script, and the daemon
    # served only solo tasks, so every task took one optimization and
    # forfeited the other. The daemon transport is preferred now, and
    # the script remains the fallback for the cases it cannot serve.
    #
    # A batch is one remote round trip, so the chown probe above ran before
    # ANY of its steps did. Ansible runs _fixup_perms2 as each task starts,
    # after the tasks before it took effect - a role's package install and
    # directory create are batched with the `command:` that becomes the user
    # they create (buluma.postgres' postgres, issue #2129) - so a refusal
    # measured at the batch's start is not final. Run the steps preceding
    # it, then ask again; only a still-refused step is ansible's failure. A
    # step at the head of the batch has nothing before it, so its refusal
    # stands exactly as before.
    private def run_batch_steps_around_chown_failure(host : Host, conn : ConnectionSettings, steps : Array(BatchScript::Step), vars : Hash(String, JSON::Any)?, bad : Int32, failure : JSON::Any) : Hash(Int32, JSON::Any)
      return {bad => failure} if bad == 0
      head = run_batch_steps(host, conn, steps[0, bad], vars)
      # The batch stopped at an earlier step, so this one never ran; it is
      # booked with the refusal the up-front probe found, as before.
      unless (0...bad).all? { |idx| head.has_key?(idx) }
        head[bad] = failure
        return head
      end
      if still = PluginManager.become_chown_probe_failure(conn, !steps[bad].become_user.nil?, steps[bad].become_user, refresh: true)
        head[bad] = still
        return head
      end
      # The earlier steps may have created more than one of the remaining
      # steps' become users, so every remaining step is probed afresh too.
      run_batch_steps(host, conn, steps[bad..], vars, reprobe_chown: true).each do |idx, result|
        head[idx + bad] = result
      end
      head
    end

    private def run_batch_steps(host : Host, conn : ConnectionSettings, steps : Array(BatchScript::Step), vars : Hash(String, JSON::Any)? = nil, reprobe_chown : Bool = false) : Hash(Int32, JSON::Any)
      # ansible fails a become task whose temp files root cannot chown to
      # the become user; steps from that one on never run (fail-fast).
      steps.each_with_index do |step, idx|
        if probed = PluginManager.become_chown_probe_failure(conn, !step.become_user.nil?, step.become_user, refresh: reprobe_chown)
          return run_batch_steps_around_chown_failure(host, conn, steps, vars, idx, probed)
        end
      end

      if result = try_daemon_batch(host, conn, steps, vars)
        return result
      end

      interpreted = interpret_batch_script(host, conn, steps)

      # Perf item 6a's safety net, on the
      # BATCH path. Item 6a lets a run skip the "which plugin binaries
      # are present on this host" round trip when a previous run already
      # verified them. If that belief is wrong - /var/tmp swept, host
      # rebuilt behind the same address - the binary is missing and the
      # group fails.
      #
      # Caught by deliberately deleting the remote staging dir behind the
      # cache's back on a live host: without this the first run
      # afterwards lost a task (ok=4 failed=1) where the pre-item-6a
      # engine completed cleanly, because that engine always did the
      # listing round trip. That is a regression, not a pre-existing
      # rough edge, which is why the recovery has to cover this path and
      # not just PluginManager#execute_remote_plugin's one-shot path.
      #
      # Re-sending the whole group after a missing binary was wrong: the
      # script fail-fasts at the missing step, so every step before it
      # already ran on the target, and running those again repeats their
      # side effects (a `file:` step reports ok on its second run because
      # the first run created the directory). Only the missing step and the
      # steps that never ran are sent again.
      resend = PluginManager.batch_steps_to_resend(interpreted, steps.map(&.module_name), conn.staging_user)
      return interpreted if resend.empty?

      # The re-upload this recovery performs fails exactly like any
      # other upload when the host has gone unreachable mid-play -
      # convert that to UNREACHABLE results for the steps being re-sent
      # (the same conversion execute_remote_plugin applies to its own
      # lazy-upload path) instead of letting the exception kill the
      # run. Any other exception still propagates.
      begin
        PluginManager.recover_missing_plugins!(host, resend.map { |idx| steps[idx].module_name }.uniq!, host.vars)
      rescue ex : SSHControllerError
        failed = JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg, "_ansible_no_module_executed" => true}.to_json)
        resend.each { |idx| interpreted[idx] = failed }
        return interpreted
      rescue ex : SshCommandNotExecutableError
        # Same controller-error shape execute_remote_plugin returns: an
        # un-spawnable ssh command line FAILS the re-sent steps (exit 2),
        # it is not an unreachable (issue #1683).
        failed = JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg}.to_json)
        resend.each { |idx| interpreted[idx] = failed }
        return interpreted
      rescue ex : PluginUnavailableError
        # The re-upload found no usable local binary (an external plugin
        # whose file is gone - issue #1755): the re-sent steps fail with
        # the same actionable message a first dispatch would have carried.
        failed = JSON.parse({"changed" => false, "failed" => true, "msg" => ex.message.to_s}.to_json)
        resend.each { |idx| interpreted[idx] = failed }
        return interpreted
      rescue ex : SSHManager::TransferFailureError
        failed = PluginManager.transfer_failure_result(ex, host.vars, host)
        resend.each { |idx| interpreted[idx] = failed }
        return interpreted
      rescue ex : PluginStagingRefusalError
        unreachable = PluginManager.staging_refusal_unreachable_result(ex, host.vars, host)
        resend.each { |idx| interpreted[idx] = unreachable }
        return interpreted
      rescue ex : SSHManager::RemoteStagingFailureError
        unreachable = PluginManager.remote_staging_unreachable_result(ex, host.vars, host)
        resend.each { |idx| interpreted[idx] = unreachable }
        return interpreted
      rescue ex
        raise ex unless SSHManager.connection_level_exception?(ex)
        detail = ex.message.to_s.strip
        unreachable = PluginManager.transport_unreachable_result(detail, host.vars, host)
        resend.each { |idx| interpreted[idx] = unreachable }
        return interpreted
      end

      # The re-send continues on the daemon path when one can serve it
      # (issue #1158): the recovery above re-uploaded the missing
      # binaries AND dropped the daemon circuit breaker's stale
      # "won't start" stamp (PluginManager.drop_stale_plugin_beliefs -
      # that stamp exists only because the spawn handshake failed
      # against the very binary that was missing), so this prefers the
      # daemon exactly like the group's first attempt did - one pipe
      # round trip, and a daemon that is now up serves every later group
      # without another spawn. The script transport stays the fallback
      # with the identical result shape (absent index = never ran).
      resend_steps = resend.map { |idx| steps[idx] }
      resent = try_daemon_batch(host, conn, resend_steps, vars) || interpret_batch_script(host, conn, resend_steps)
      resend.each_with_index do |idx, pos|
        if result = resent[pos]?
          interpreted[idx] = result
        else
          interpreted.delete(idx)
        end
      end
      interpreted
    end

    private def interpret_batch_script(host : Host, conn : ConnectionSettings, steps : Array(BatchScript::Step)) : Hash(Int32, JSON::Any)
      script_results, restart = run_batch_script(host, conn, steps)
      interpreted = interpret_script_results(host, conn, steps, script_results)
      if idx = restart
        return interpreted if idx >= steps.size
        interpret_batch_script(host, conn, steps[idx..]).each do |sub_idx, result|
          interpreted[sub_idx + idx] = result
        end
      end
      interpreted
    end

    private def interpret_script_results(host : Host, conn : ConnectionSettings, steps : Array(BatchScript::Step), script_results : Hash(Int32, BatchScript::StepResult)) : Hash(Int32, JSON::Any)
      interpreted = Hash(Int32, JSON::Any).new
      script_results.each do |idx, step_result|
        step = steps[idx]
        become = !step.become_user.nil?
        # ansible fails the task itself when an admin connection user
        # cannot chown to the become_user (see become_chown_failure_result);
        # the batch path must word it the same way the one-shot
        # PluginManager path does, before the generic parse gets a look in.
        failure = if PluginManager.become_needed?(become, step.become_user, conn.become_baseline_user)
                    PluginManager.become_chown_failure_result(step_result.exit_code, step_result.stderr, step.become_user, conn.become_baseline_user, conn.admin_users)
                  end
        interpreted[idx] = failure || PluginManager.interpret_remote_result(step_result.exit_code, step_result.stdout, step_result.stderr)
      end
      interpreted
    end

    # Returns nil when this group cannot (or should not) go over a
    # daemon, so the caller falls back to the script transport.
    #
    # The eligibility rule is one line of real substance: a daemon is a
    # single resident process running as ONE user, so every step in the
    # request has to agree on become_user. A group mixing `become: true`
    # and unprivileged tasks is left to the script, which resolves
    # privilege per step via its own `sudo -n -u ... --` prefix. That is
    # deliberately not "split the group into runs and send several
    # requests": each request is a round trip, and a group that needs
    # three of them is no longer obviously cheaper than the one script
    # the fallback already sends.
    #
    # When the daemon request never went out this returns nil and the whole
    # group is re-sent as a script. A request that WAS dispatched and whose
    # response was lost (SSHManager::DaemonDispatchUnknownError) is a
    # different matter: the steps may have run, so re-sending them could
    # double-apply a non-idempotent module. Those members each get the
    # daemon-unknown failure result instead - failing the task like the solo
    # path does, and never leaving a member with no cache entry at all,
    # which execute_batch_group's contract would read as "skipped".
    private def try_daemon_batch(host : Host, conn : ConnectionSettings, steps : Array(BatchScript::Step), vars : Hash(String, JSON::Any)? = nil) : Hash(Int32, JSON::Any)?
      return nil unless PluginManager.daemon_enabled?
      # SSM sessions are not SSH daemons; the script transport below is
      # the only batch path for an SSM host.
      return nil if conn.ssm?
      return nil if steps.empty?

      become_user = steps.first.become_user
      return nil unless steps.all? { |step| step.become_user == become_user }
      # Any task-configured become_flags only the script transport's
      # per-step sudo wrapper honours (the daemon spawns once under fixed
      # flags, with no become_flags ever reaching sudo) must not take the
      # daemon - issue #1486's `-E` loses SSH_AUTH_SOCK there, just as
      # issue #716's `--login` loses the become user's login profile.
      return nil if steps.any? { |step| PluginManager.become_flags_set?(step.become_flags) }
      # Same reasoning for the become METHOD: the daemon is spawned once
      # under sudo's wrapper, so a `su` step in the group would silently
      # run under the wrong become plugin (issue #2509).
      return nil unless steps.all? { |step| PluginManager.sudo_become_method?(step.become_method) }
      return nil if steps.any?(&.module_name.empty?)
      # Every other daemon-eligibility reason has to gate a BATCH too, not
      # just the solo path: an external module plugin (issue #1755) is never
      # daemon-eligible (its dispatch table is compiled into the fat binary),
      # and the same holds for anything else that ends up in
      # DAEMON_INELIGIBLE_PLUGINS. Skipping the whole group (rather than
      # splitting out just the ineligible step) keeps the group's results in
      # one call and costs only the daemon's speedup for that group.
      return nil if steps.any? { |step| !PluginManager.daemon_eligible?(step.module_name, false, step.become_flags, step.become_method) }

      ssh_user = conn.user
      return nil if SSHManager.daemon_unavailable?(conn.conn_host, ssh_user, conn.port, become_user,
                      SSHManager.connection_sig(conn.identity_file, conn.ssh_extra_options, SSHManager.password_for(conn.conn_host, ssh_user, conn.port), conn.ssh_executable))

      payload = steps.map do |step|
        {
          module_name:   step.module_name,
          config:        JSON.parse(step.config_json),
          ignore_errors: step.ignore_errors?,
        }
      end

      begin
        results = SSHManager.daemon_send_batch(
          conn.conn_host,
          ssh_user,
          conn.port,
          "#{PluginManager.remote_plugin_dir(ssh_user)}/#{steps.first.module_name}",
          payload,
          identity_file: conn.identity_file,
          become_user: become_user,
          become_password: Passwords.become(vars, host),
          extra_args: conn.ssh_extra_options,
          ssh_executable: conn.ssh_executable,
          term: PluginManager.remote_term_forwarding(vars, conn),
          connection: conn
        )
        # Same normalization the script transport applies one frame up in
        # interpret_batch_script: a successful module's wire JSON carries
        # no "failed" key (BasePlugin#to_json omits it, like Ansible's
        # module protocol - the controller backfills failed: false), so a
        # daemon-batched result without it would break a sibling
        # `when: registered["failed"]` block. The daemon-side run_batch
        # backfills too; this also covers a stale pre-fix daemon binary.
        results.each do |idx, result|
          results[idx] = PluginManager.normalize_module_result(result)
        end
        results
      rescue ex : SSHManager::DaemonEnvStaleError
        if ex.resume_index <= 0
          nil
        else
          partial = Hash(Int32, JSON::Any).new
          ex.completed.each do |idx, result|
            partial[idx] = PluginManager.normalize_module_result(result)
          end
          rest = steps[ex.resume_index..]
          if rest.empty?
            partial
          else
            run_batch_steps(host, conn, rest, vars).each do |idx, result|
              partial[idx + ex.resume_index] = result
            end
            partial
          end
        end
      rescue ex : SSHManager::DaemonDispatchUnknownError
        # The batch reached the daemon and its answer did not come back: the
        # steps may have run, so every member gets the unknown-dispatch
        # verdict rather than a script re-send that could apply a
        # non-idempotent module twice.
        unknown = PluginManager.daemon_dispatch_unknown_result(ex, SSHUnreachableMsg.pipelining_enabled?(vars), conn.conn_host)
        steps.each_index.each_with_object(Hash(Int32, JSON::Any).new) { |idx, failed| failed[idx] = unknown }
      rescue ex : SSHManager::SshTransportFailureError | IO::Error | JSON::ParseException
        # The daemon never served the request: the ssh spawn/pipe failed,
        # the handshake was unreadable, or the transport died. Fall back
        # to the script transport for this group.
        nil
      rescue ex
        # SSHManager's timeout and PluginDaemon's handshake legs raise
        # plain Exceptions, not transport classes; those are "daemon
        # unavailable", not daemon bugs, so keep the script fallback for
        # their exact messages and let anything else propagate.
        message = ex.message.to_s
        if message.includes?("daemon request timed out") ||
           message.starts_with?("daemon greeting was not 'ready'") ||
           message.starts_with?("daemon did not greet within") ||
           message.includes?("frame too large")
          nil
        else
          raise ex
        end
      end
    end

    private def run_batch_script(host : Host, conn : ConnectionSettings, steps : Array(BatchScript::Step)) : {Hash(Int32, BatchScript::StepResult), Int32?}
      batch_id = Random::Secure.hex(8)
      script = BatchScript.build(batch_id, steps, conn.staging_user)
      raw = SSHManager.exec_script(conn.conn_host, conn.user, script, conn.port, identity_file: conn.identity_file, extra_args: conn.ssh_extra_options, ssh_executable: conn.ssh_executable, connection: conn)
      parsed = BatchScript.parse(raw[:stdout])

      # The batch transport only ever sees the SSH invocation's STDOUT -
      # BatchScript.parse reads nothing else - so a host the SSH
      # transport itself cannot reach comes back as an EMPTY parse (no
      # step ran, and ssh's own "ssh: connect to host ..." evidence sits
      # in stderr where this path used to drop it). Every member of the
      # group would then be silently treated as skipped instead of
      # failing. When nothing ran AND the stderr names the transport,
      # hand every step the same failure so interpret_remote_result -
      # via the shared pattern list - stamps it unreachable like the
      # solo path does. A batch that RAN (any step has a result) is left
      # untouched: its per-step rc/stdout/stderr are the real evidence.
      if parsed.empty? && SSHManager.connection_level_failure?(raw[:exit_code], raw[:stderr], raw[:stdout])
        steps.each_index do |idx|
          parsed[idx] = BatchScript::StepResult.new(raw[:exit_code], raw[:stdout], raw[:stderr])
        end
      end

      # A batch script that COMPLETED always exits 0 (a failing step
      # dumps and exits 0; the staging-safety refusals exit 75), so an
      # ssh-level 255 means the TRANSPORT died mid-script. Per-step
      # results are streamed as they complete (see BatchScript.build),
      # so the steps that finished before the death are already in the
      # captured stdout and #parse recovers them - real Ansible, which
      # runs every task as its own ssh round trip, books those completed
      # tasks as ok (live-verified on Atlantic.net, probe role
      # kop_sshd_batch vs ansible-core 2.19.11, 2026-10-08: real recapped
      # `ok=2 unreachable=1` - gather_facts plus the pre-death task -
      # while this engine recapped `ok=1`, having lost the completed
      # step with the dead transport). Only the steps whose results
      # never arrived get the transport's own evidence as a synthetic
      # StepResult, which interpret_remote_result classifies as
      # UNREACHABLE - without this they would have no cache entry at
      # all, which execute_batch_group's contract reads as "skipped",
      # silently NOT running tasks the playbook asked for.
      BatchScript.stamp_missing_on_transport_death(parsed, raw[:exit_code], raw[:stderr], steps.size)
      # The transport-death stamping only answers ssh's own 255; the
      # script's OWN pre-step aborts (the staging-safety refusals' exit
      # 75, a full disk failing the batch dir's mkdir) leave every step
      # resultless too, and would silently skip the whole group - see
      # stamp_missing_on_nonzero_exit for the round that exposed it.
      BatchScript.stamp_missing_on_nonzero_exit(parsed, raw[:exit_code], raw[:stderr], steps.size)

      {parsed, BatchScript.restart_index(raw[:stdout])}
    end

    # Prepares one batch-group member up to (but not including) the
    # actual remote call - when: has already been checked by the caller.
    # Mirrors execute_task_once's own param-substitution/action-plugin/
    # config-building steps exactly, so a batched task's config is
    # byte-for-byte what a solo execution would have sent.
    #
    # Returns a JSON::Any if the task already has a final result without
    # ever needing a remote call (only possible today via an action
    # plugin - e.g. template: - failing to render, or an invalid
    # become_user:), or a BatchScript::Step ready to send otherwise.
    # Resolves a task's real become: value, re-rendering task.become_kw.expr
    # against live vars if the YAML source was a templated expression
    # (`become: "{{ vault_privileged_install }}"`) rather than a literal
    # boolean. Parse time has no host/role vars context to render this
    # against, so the parser stashes the raw expression text and this is
    # where it actually gets evaluated - falls back to task.become (the
    # parser's best-effort literal guess) if there's no expr, or if
    # rendering it produces something ConditionalEvaluator can't use.
    # A task's effective check mode: its own `check_mode:` when it has
    # one, otherwise the run-wide `--check` flag. Ansible honours
    # BOTH directions (verified against ansible-core 2.19.4):
    # `check_mode: true` simulates a task during an ordinary run, and
    # `check_mode: false` lets a task really execute during a `--check`
    # run - the usual reason being a read-only `command:` whose output
    # the rest of the play needs in order to be simulated at all.
    #
    # Note what this deliberately does NOT touch: the
    # `ansible_check_mode` magic var stays bound to the RUN's mode, not
    # the task's. Live-verified - a `check_mode: true` task inside an
    # ordinary run still sees `ansible_check_mode == false`.
    # The failed-result shape shared by prepare_batch_step (batched) and
    # execute_task_once (solo) when an action plugin reports failure:
    # the same keys, key order, raised-exception marking and debug-shape
    # fixup at both sites; the caller applies its own changed:/failed_when:
    # route (batched defers its block) to the result this returns.
    private def action_plugin_failure_result(task : Task, action_result : ActionResult, host : Host) : JSON::Any
      failed = {
        "changed" => false,
        "failed"  => true,
        "msg"     => action_result.error_message || "Action plugin failed",
      } of String => Bool | String | Int32
      # An ACTION-level failure (a bare AnsibleActionFail raised by the
      # plugin itself) renders without the "Module failed." chain segment -
      # see ActionResult#action_level. A crash_failure's msg is Ansible's
      # own "Task failed: <exception>" wrapper while its [ERROR] block text
      # stays bare - see ActionResult#error_detail.
      failed["_ansible_action_level"] = true if action_result.action_level?
      if detail = action_result.error_detail?
        failed["_ansible_error_detail"] = detail
      end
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
      if cause_help = action_result.error_cause_help?
        failed["_ansible_error_cause_help"] = cause_help
      end
      if undef_origin = undef_chain_result_origin(task, action_result, host)
        failed["_ansible_undef_chain_origin"] = undef_origin
      end
      result_json = JSON.parse(failed.to_json)
      Krikri.mark_failed_key_order(result_json, FAILED_KEY_ORDER_MSG_FIRST)
      # A bare AnsibleActionFail or an uncaught crash in the action plugin
      # never reaches real's changed_when:/failed_when: evaluation - see
      # Krikri::RAISED_ACTION_EXCEPTION_KEY.
      Krikri.mark_raised_action_exception(result_json) if action_result.action_level? || action_result.raised_exception?
      shape_debug_var_expression_failure(task, result_json)
      result_json
    end

    # The pre-conditional become:/become_user: render shared by
    # execute_batch_group (batch-build) and execute_task_once: each
    # keyword is rendered (or its error captured) ahead of when:, so a
    # skipped task still emits its fact deprecations and a passing one
    # reuses the verdict instead of templating twice. Crystal locals
    # cannot be returned-and-assigned here, so this returns the five
    # slots as a tuple in (flag_done, flag_error, user, user_done,
    # user_error) order.
    private def pre_render_become_keywords(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : {Bool, Exception?, String?, Bool, Exception?}
      flag_done = false
      flag_error : Exception? = nil
      user : String? = nil
      user_done = false
      user_error : Exception? = nil
      if task.when_condition
        begin
          resolve_task_become_flag(task, host, vars_context, substitutor)
          flag_done = true
        rescue ex
          flag_error = ex
        end
        begin
          user = resolve_task_become_user(task, host, vars_context, substitutor)
          user_done = true
        rescue ex
          user_error = ex
        end
      end
      {flag_done, flag_error, user, user_done, user_error}
    end

    # Queue-order become resolution shared by prepare_batch_step and the
    # pre-become pass of execute_task_once (which returns its failure
    # JSON directly): become: first, then the already-rendered
    # become_user:, raising the captured UndefinedVariableError in
    # place. Returns the substituted become_user:, or the failure JSON
    # the caller must return - distinguished by the caller checking
    # is_a?(JSON::Any). (A block form would need a second helper for
    # the solo site's different failure routing, so the union return
    # keeps one implementation.)
    private def resolve_become_user_or_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor, pre_flag_done : Bool, pre_flag_error : Exception?, pre_user : String?, pre_user_done : Bool, pre_user_error : Exception?) : String? | JSON::Any
      unless pre_flag_done
        if pre_flag_error.is_a?(UndefinedVariableError)
          return keyword_failure_json(pre_flag_error.as(UndefinedVariableError), task)
        elsif task.become_kw.expr
          begin
            resolve_task_become_flag(task, host, vars_context, substitutor)
          rescue ex : UndefinedVariableError
            return keyword_failure_json(ex, task)
          end
        end
      end
      if pre_user_done
        pre_user
      elsif pre_user_error.is_a?(UndefinedVariableError)
        keyword_failure_json(pre_user_error.as(UndefinedVariableError), task)
      else
        begin
          resolve_task_become_user(task, host, vars_context, substitutor)
        rescue ex : UndefinedVariableError
          keyword_failure_json(ex, task)
        end
      end
    end

    # The shared arg-finalization funnel for prepare_batch_step and
    # execute_task_once: walks the Stage B task post-validate in real's
    # Task fattribute order (block-name chain, late remote_user,
    # environment, the post-validate keyword gates, optional templated
    # action resolution, then module args) and turns a failure into
    # Ansible's per-task failure result. Returns
    # {task, substituted_params, substituted_env, failure}: *task* is the
    # copy resolve_templated_action may return (the input otherwise),
    # params/env are the rendered values on success, and *failure* is nil
    # on success or the ready-to-return JSON::Any result.
    #
    # A BlockNameKeywordError is a KEYWORD failure in ansible (the child
    # fails at "Error processing keyword 'name'"), not a task-arg
    # finalization one - its own three-link chain, no "Finalization of
    # task args" middle link. Any other raised exception during the
    # substitution is Ansible's "finalization of task args failed" hard
    # stop: one clean failed task (one recap entry; the play continues
    # per when:/rescue: semantics), with changed: false (2.21.6's shape).
    # lookup('url', ...) hitting a real HTTP error is the pre-existing
    # case this class of rescue was built for; a strict:
    # UndefinedVariableError would otherwise crash the whole run instead
    # of failing just this task.
    #
    # The [ERROR] chain block is STASHED, never printed inline: both
    # callers run during batch-build (prepare_batch_step for every
    # member, and execute_task_once as a batch group's detour member)
    # before the earlier members' results display - an inline print here
    # put the block ahead of the previous task's changed: line (issue #14,
    # pylabs.nginx). The display path prints it under this task's own
    # banner, just before the fatal line; the solo path's display comes
    # through the same flush, at the same relative position the inline
    # print had.
    #
    # Deliberately NOT routed through apply_changed_failed_when:
    # failed_when:/changed_when: only reinterpret a MODULE result, and
    # arg finalization failed before any module ran - Ansible
    # (ansible-core 2.19) still reports `fatal: ... Finalization of task
    # args ... failed` on this task even with `failed_when: false` set
    # (previously the finalization failure was funneled through
    # failed_when: like a runtime result, so `failed_when: false`
    # swallowed it as `ok:` and the play continued to the next task).
    # ignore_errors: still applies downstream (Ansible honors it here:
    # ignored=1, play continues), which this plain failed result
    # preserves.
    private def finalize_task_args(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      substitutor : VarSubstitutor,
      resolve_action : Bool = false,
    ) : {Task, Hash(String, String), Hash(String, String)?, JSON::Any?}
      substituted_env : Hash(String, String)? = nil
      substituted_params = Hash(String, String).new
      begin
        substitute_block_name_chain(task, substitutor)
        # The task post-validate's own pass, for a host whose connection
        # user is a magic variable (see #render_task_remote_user's late
        # paragraph): the keyword's template renders here, after the
        # become family and immediately ahead of the args, exactly as
        # real's does.
        render_task_remote_user(task, host, substitutor, late: true)
        # environment: sits ahead of run_once:/ignore_errors:/timeout: and
        # the module args in real's Task fattribute order (Task.post_validate
        # walks environment before no_log, run_once, ignore_errors, timeout,
        # debugger, args) - an undefined environment wins over them.
        substituted_env = substitute_task_environment(task, substitutor)
        if error = post_environment_keyword_invalid_error(task, host, vars_context)
          return {task, substituted_params, substituted_env, keyword_failure_json(error, task)}
        end
        # ignore_errors: is post-validated with the rest of the keywords and
        # ahead of the args (issue #2471): an undefined name fails the
        # member before its module runs rather than being ignored.
        if error = ignore_errors_keyword_undefined_error(task, vars_context)
          return {task, substituted_params, substituted_env, keyword_failure_json(error, task)}
        end
        task = resolve_templated_action(task, substitutor) if resolve_action
        if error = task_args_mixed_key_error(task)
          raise error
        end
        args_failure, args_extra = resolve_templated_args(task, substitutor)
        if failed = args_failure
          return {task, substituted_params, substituted_env, failed}
        end
        substituted_params = expand_templated_args(substitute_task_params(task.params, substitutor, native_containers: task.module_name.ends_with?("set_fact"), module_name: task.module_name, task: task), substitutor, task)
        substituted_params = merge_templated_args_params(task, substituted_params, args_extra)
      rescue ex : BlockNameKeywordError
        return {task, substituted_params, substituted_env, block_name_keyword_failure_json(ex, task)}
      rescue ex
        failed = ex.is_a?(TaskKeywordError) ? keyword_failure_json(ex, task) : finalization_failure_json(ex, task)
        if ex.is_a?(UndefinedVariableError) && (text = finalization_error_block_text(task, ex, host, vars_context))
          TaskExecutor.stash_finalization_error_block(failed, text)
        end
        return {task, substituted_params, substituted_env, failed}
      end
      {task, substituted_params, substituted_env, nil}
    end

    # TaskArgsChainTemplar.as_dict sorts the union of the task's arg
    # layers; a string key mixed with a non-string one raises CPython's
    # "'<' not supported..." TypeError before any values templated or any
    # action/module validation runs (issue #3627).
    private def task_args_mixed_key_error(task : Task) : TaskArgsKeySortError?
      string_key = false
      nonstring_key : String? = nil
      task.params.each_key do |key|
        if key.starts_with?(Krikri::VARNAME_KEY_TYPE_PREFIX)
          nonstring_key ||= key
        else
          string_key = true
        end
      end
      return nil unless string_key && (key = nonstring_key)
      native = Krikri.varname_key_native(key) || return nil
      TaskArgsKeySortError.new("'<' not supported between instances of '_AnsibleTaggedStr' and '#{Krikri.key_crash_type_name(native)}'")
    end

    private record PreArgKeywordState,
      become_user : String?,
      become_flags : String?,
      become_method : String?,
      environment : Hash(String, String)?,
      task : Task,
      params : Hash(String, String)

    private def resolve_become_flags_and_method_or_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : {String?, String?} | JSON::Any
      flags = begin
        resolve_task_become_flags(task, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end
      method = begin
        resolve_task_become_method(task, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end
      {flags, method}
    end

    private def validate_pre_arg_keywords(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      substitutor : VarSubstitutor,
      pre_become_flag_done : Bool,
      pre_become_flag_error : Exception?,
      pre_become_user : String?,
      pre_become_user_done : Bool,
      pre_become_user_error : Exception?,
      resolve_become_extras : Bool = true,
      notify_cache : Bool = true,
      fail_unresolvable_directive : Bool = false,
      resolve_action_name : Bool = false,
    ) : PreArgKeywordState | JSON::Any
      # become: before become_user: - PlayContext declares them in that
      # order, so an undefined become: wins the keyword error over an
      # undefined become_user:, and a task naming a fact in both prints its
      # two deprecation blocks in that order (live-verified vs 2.21.6).
      # Ansible templates the become_user keyword before any module arg is
      # finalized (see resolve_become_user_or_failure): a member with a
      # `when:` already rendered it ahead of its conditional
      # (execute_batch_group's pre-render, issue #1427).
      substituted_become_user = resolve_become_user_or_failure(task, host, vars_context, substitutor, pre_become_flag_done, pre_become_flag_error, pre_become_user, pre_become_user_done, pre_become_user_error)
      return substituted_become_user if substituted_become_user.is_a?(JSON::Any)
      substituted_become_flags : String? = nil
      substituted_become_method : String? = nil
      if resolve_become_extras
        extras = resolve_become_flags_and_method_or_failure(task, host, vars_context, substitutor)
        return extras if extras.is_a?(JSON::Any)
        substituted_become_flags, substituted_become_method = extras
      end

      # Issue #735: ansible post-validates the diff:/check_mode: bool
      # keywords the same way, so a value boolean() refuses fails the
      # task with its own keyword error before any arg templating.
      if error = pre_environment_keyword_invalid_error(task, host, vars_context)
        return keyword_failure_json(error, task)
      end

      # Same no_log keyword-templating probe as execute_task_once (issue
      # #317): the batched remote path must fail the task identically
      # instead of sending it to the remote code while masked.
      if no_log_error = no_log_keyword_error(task, vars_context)
        return no_log_keyword_failure_json(task, no_log_error)
      end

      # ansible 2.19.11 resolves an action:/local_action: directive's
      # module BEFORE templating the task args: observed live with an
      # undefined variable in the args, the failure is "Cannot resolve
      # '...' to an action or module." (rc=2), not "Finalization of task
      # args ... failed" - the undefined variable never surfaces. A
      # reached task whose directive module is definitively unresolvable
      # therefore fails HERE, before arg templating. As with the
      # unavailable-module skip below, a role-private library/ source
      # still runs (same python_module_source_for condition), and this
      # failure never registers in reachable_unavailable_modules - it is
      # the task's own rc=2, not the engine-limit exit-4 accounting (a
      # when:-false task skips upstream in when_passes? with no
      # registration either).
      if fail_unresolvable_directive && task.unresolvable_directive_module? && python_module_source_for(task).nil?
        return unresolvable_directive_module_failure(task)
      end

      # Real templates the task's notify list with the task, after the
      # conditional and before the module runs (see
      # #render_notify_post_validate), so its fact deprecation is raised
      # even when the result ends up unchanged or failed.
      if notify_failure = notify_post_validate_failure(task, host, vars_context, substitutor, cache: notify_cache)
        return notify_failure
      end

      emit_directive_module_deprecation(task)

      task, substituted_params, substituted_env, arg_failure = finalize_task_args(task, host, vars_context, substitutor, resolve_action: resolve_action_name)
      return arg_failure if arg_failure

      PreArgKeywordState.new(substituted_become_user, substituted_become_flags, substituted_become_method, substituted_env, task, substituted_params)
    end

    private def prepare_batch_step(task : Task, host : Host, vars_context : Hash(String, JSON::Any), shared : VarSubstitutor? = nil, pre_become_flag_done : Bool = false, pre_become_flag_error : Exception? = nil, pre_become_user : String? = nil, pre_become_user_done : Bool = false, pre_become_user_error : Exception? = nil) : JSON::Any | BatchScript::Step
      substitutor = shared || VarSubstitutor.new(vars: vars_context, host_name: host.name)

      # ansible post-validates PlayContext before the task's own keywords,
      # so a connection keyword failing its strict template is what a
      # when:-passing batched member reports first (issue #1419).
      begin
        check_task_connection_password(task, host, vars_context, substitutor)
      rescue ex : ConnectionKeywordError
        return keyword_failure_json(ex, task)
      end

      state = validate_pre_arg_keywords(task, host, vars_context, substitutor,
        pre_become_flag_done, pre_become_flag_error, pre_become_user, pre_become_user_done, pre_become_user_error)
      return state if state.is_a?(JSON::Any)
      substituted_become_user = state.become_user
      substituted_become_flags = state.become_flags
      substituted_become_method = state.become_method
      substituted_env = state.environment
      substituted_params = state.params

      warn_groupby_storage(task)
      warn_markup_storage(task)
      substituted_params = resolve_role_relative_src(task, substituted_params)
      # Same pre-inline copy src+content gate as execute_task_once (see
      # there) - the batched path must fail identically.
      if violation = copy_internal_param_failure(task, substituted_params)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end
      if violation = copy_src_content_conflict(task, substituted_params)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end
      if violation = copy_literal_type_failure(task, substituted_params)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end
      copied = inline_copy_source_content(task, substituted_params, host, vars_context, context_first: true, substitutor: substitutor)
      if copied.is_a?(JSON::Any)
        return apply_batch_build_changed_failed_when(task, copied, vars_context, host)
      end
      substituted_params = copied
      # Ansible's unarchive/assemble action plugins crash on non-string
      # literal args at their own controller-side touch points, before
      # the src staging paths could leak the marker into a message or
      # upload path - see unarchive_assemble_literal_type_failure.
      if violation = unarchive_assemble_literal_type_failure(task, substituted_params)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end
      staged = stage_controller_side_src(task, substituted_params, host, vars_context, context_first: true)
      if staged.is_a?(JSON::Any)
        return apply_batch_build_changed_failed_when(task, staged, vars_context, host)
      end
      substituted_params = staged

      # Action-only directives: pre-action validation gate (see
      # execute_task_once's identical hook).
      if violation = argspec_validation_result(task, substituted_params, vars_context, action_level_only: true, check_mode: resolve_task_check_mode(task, vars_context), task_environment: substituted_env)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end

      # Ansible's assemble action expands the destination's user path itself
      # after the fragments are staged and before the copy module ever
      # validates anything - so a non-string literal dest crashes the
      # action instead of failing the copy spec. See
      # assemble_dest_expand_failure.
      if violation = assemble_dest_expand_failure(task, substituted_params)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end

      # Ansible's dest expand crash fires only after the src lookup succeeded
      # - here that is after inline_copy_source_content above - and after
      # the required-argument checks (see execute_task_once's identical
      # hook placement).
      if violation = copy_dest_expand_failure(task, substituted_params)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end

      # Ansible's add_host: the name failure / groups failure (action stage)
      # and the inventory.add_host name crash (result-processing stage,
      # which aborts the whole run) - see add_host_literal_type_failure.
      # Same hook as execute_task_once's own, for the batched path.
      if violation = add_host_literal_type_failure(task, substituted_params, host, vars_context, substitutor)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end

      # Ansible validates the become: keyword for every task before any
      # action plugin runs, so a non-boolean templated become: fails debug:
      # and the other controller-side actions too (issue #143). The value
      # also rides into the dispatch: real's action plugin reads
      # play_context.become (synchronize derives its remote rsync's
      # --rsync-path from it).
      task_become = begin
        resolve_task_become(task, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end

      # Same connection-time shell-plugin failure the solo path reports
      # (see execute_task_once): a batched member whose ansible_shell_type
      # names no plugin must fail like real's connection construction
      # instead of being shipped over the batch script's ssh transport
      # (issue #2879).
      if message = shell_plugin_failure_message(vars_context)
        return JSON.parse({"changed" => false, "failed" => true, "msg" => message}.to_json)
      end

      # The gather_facts action's own `parallel:` conversion runs inside the
      # action plugin, i.e. after the become: keyword check and before any
      # fact module - see gather_facts_parallel_failure.
      if violation = gather_facts_parallel_failure(task, substituted_params, vars_context)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end

      # The gather_facts action's FACTS_MODULES resolution - see
      # gather_facts_modules_failure.
      if violation = gather_facts_modules_failure(task, substituted_params, vars_context)
        return apply_batch_build_changed_failed_when(task, violation, vars_context, host)
      end

      if ActionPluginManager.has_action_plugin?(task.module_name) && !python_action_plugin_task?(task)
        # task_host is the TASK's own host, passed only when delegate_to: is
        # in play - synchronize's dest_is_local branch (delegate_to naming
        # the task's own host) must not fire for a plain remote task, or the
        # module binary gets dispatched ONTO the target host and pull mode
        # rsyncs a controller-only dest path there (softasap.sa-vpn-softether
        # round 2300304: "mkdir /home/labros/... failed: No such file or
        # directory"). Batchable tasks never carry delegate_to:, so this is
        # nil in practice here.
        action_result = ActionPluginManager.execute_action(task.module_name, substituted_params, vars_context, host, @inventory, task.delegate_to ? host : nil, resolve_task_check_mode(task, vars_context), nil, task.action_name,
          task_source_file: task.source_file, task_source_line: task.source_line, task_raw_params: task.params,
          become: task_become, become_user: substituted_become_user,
          diff_mode: resolve_task_diff_mode(task, vars_context), async_seconds: task.async_seconds)
        emit_assert_that_deprecations(task, substituted_params, action_result, vars_context)

        unless action_result.success?
          result_json = action_plugin_failure_result(task, action_result, host)
          return apply_batch_build_changed_failed_when(task, result_json, vars_context, host)
        end

        bump_hv_generation_for_add_host(task.module_name)

        # debug:/assert:/fail:/set_fact:/pause: - the action plugin
        # already computed the whole task result on the controller (see
        # ActionResult#final_result's own comment). No module upload/
        # dispatch of any kind, batched or not.
        if final = action_result.final_result
          # Same deferred discovery stamp the batched argspec-violation path
          # uses below: batch-build computes this before the group's earlier
          # members run, so stamp in task position.
          return apply_batch_build_changed_failed_when(task, defer_interpreter_discovery_stamp(final), vars_context, host)
        end

        substituted_params = action_result.modified_params || substituted_params
      end

      # Same argspec-validation gates as execute_task_once (see there) -
      # batched tasks must fail on a typo'd option exactly like
      # non-batched ones. raw: with no `_raw_params` never reaches them:
      # real's raw action crashes/skips before any module-side validation
      # would run (see the helper's own comment).
      substituted_params = drop_empty_free_form_command(task, substituted_params)
      substituted_params = raw_missing_command_params(task, substituted_params)
      if raw_skip = raw_check_mode_skip(task, resolve_task_check_mode(task, vars_context))
        return apply_batch_build_changed_failed_when(task, raw_skip, vars_context, host)
      end
      if raw_failure = raw_missing_raw_params_failure(task, substituted_params, resolve_task_check_mode(task, vars_context))
        return apply_batch_build_changed_failed_when(task, raw_failure, vars_context, host) if raw_failure["skipped"]?
        return raw_failure
      end
      if violation = argspec_validation_result(task, substituted_params, vars_context, action_level_only: false, check_mode: resolve_task_check_mode(task, vars_context), task_environment: substituted_env)
        # Same interpreter-discovery stamp execute_task_once's identical hook
        # applies (see there for why a module-spec rejection carries one:
        # issue #3027) - but DEFERRED: batch-build computes this result
        # before the group's earlier members have run, so a stamp decided
        # here would fire even when an earlier clean member has already
        # persisted discovery (where real prints the plain shape), and would
        # miss one whose earlier member's failure left discovery pending.
        # The marker rides the result to the group's ordered result phase
        # (execute_batch_group / execute_looped_task_batched), which stamps
        # it in task position via apply_deferred_discovery_stamp.
        return apply_batch_build_changed_failed_when(task, defer_interpreter_discovery_stamp(violation), vars_context, host)
      end

      become = begin
        resolve_task_become(task, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end
      become_user = nil

      if become
        candidate = substituted_become_user
        become_user = (candidate.nil? || candidate.empty?) ? "root" : candidate

        unless PluginManager.valid_become_user?(become_user)
          failed = JSON.parse({
            "changed" => false,
            "failed"  => true,
            "msg"     => "become_user #{become_user.inspect} is not a valid username",
          }.to_json)
          return apply_batch_build_changed_failed_when(task, failed, vars_context, host)
        end
      end

      # Same override execute_remote_plugin applies to the wire payload
      # only (never to vars_context itself, which stays the controller's
      # own view for when:/changed_when:/failed_when: evaluation) - once
      # a plugin is actually running on the remote, its own internal
      # local-vs-remote logic needs to see itself as local.
      remote_vars_context = vars_context.dup
      remote_vars_context["ansible_connection"] = JSON::Any.new("local")

      # The spawn plugins manufacture a controlling terminal only for a
      # remote dispatch (see execute_task_once's own marker): a batched
      # step always runs on the target, over the same ssh -tt real gives it.
      if PluginManager.remote_execution?(task.module_name, host, vars_context, context_first: true)
        substituted_params = substituted_params.dup
        substituted_params["__krikri_remote_tty"] = "1"
        add_facts_ssh_session_markers(substituted_params, task, vars_context)
      end

      config_json = build_plugin_config(task, host, substituted_params, remote_vars_context, substituted_become_user, substituted_env, become_flag: become, become_method: substituted_become_method)

      # The batch script runs the plugin binary directly, so it must be on
      # the target before the script is built - pre-upload cannot see
      # modules that only appear inside a runtime include_tasks:.
      # Same transport-failure conversion execute_remote_plugin applies:
      # the returned unreachable result flows through the callers'
      # JSON::Any branch into finish_single_task, which books it exactly
      # like the pre-run unreachable pass does.
      begin
        PluginManager.ensure_uploaded(host, task.module_name, vars_context)
      rescue ex : PluginUnavailableError
        # Same failed-task shape the plugin dispatch itself returns for
        # this (see execute_remote_plugin's typed rescue): one clean
        # failed task with the actionable message, never an unhandled
        # crash and never a bogus UNREACHABLE.
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.message.to_s}.to_json)
      rescue ex : PluginStagingRefusalError
        # Same UNREACHABLE result the pre-upload pass and solo dispatch
        # produce for a refused staging tree (issue #3583) - this path
        # also serves looped tasks (execute_looped_task_batched).
        return PluginManager.staging_refusal_unreachable_result(ex, vars_context, host)
      rescue ex : SSHManager::RemoteStagingFailureError
        return PluginManager.remote_staging_unreachable_result(ex, vars_context, host)
      rescue ex : SSHManager::TransferFailureError
        return PluginManager.transfer_failure_result(ex, vars_context, host)
      rescue ex : SSHControllerError
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg, "_ansible_no_module_executed" => true}.to_json)
      rescue ex : SshCommandNotExecutableError
        # Same controller-error shape execute_remote_plugin returns: an
        # un-spawnable ssh command line FAILS the task (exit 2), it is
        # not an unreachable (issue #1683).
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg}.to_json)
      rescue ex
        raise ex unless SSHManager.connection_level_exception?(ex)
        detail = ex.message.to_s.strip
        return PluginManager.transport_unreachable_result(detail, vars_context, host)
      end
      step_conn = ConnectionSettings.resolve(host, vars_context)
      plugin_target = PluginManager.remote_plugin_target(task.module_name, become, become_user, step_conn.become_baseline_user, Passwords.become(vars_context, host), substituted_become_flags, PluginManager.remote_term_forwarding(vars_context, step_conn), step_conn.staging_user, substituted_become_method)

      # The daemon transport (item 3) dispatches by module NAME inside an
      # already-running process, and takes its privilege from which
      # daemon the request is sent to - hence both of these alongside the
      # script transport's own `sudo`-prefixed target string. `nil`
      # become_user means "no become", which is a DIFFERENT daemon from
      # `"root"`, so the distinction is carried through rather than
      # normalized away.
      # Same "is this escalation a no-op?" test the script transport's own
      # target string already went through (PluginManager.become_needed?):
      # a `become: true` to the user we already are needs no daemon of its
      # own, and asking for one would spawn it under a `sudo` that
      # Ansible never runs - and that a minimal host may not even have.
      BatchScript::Step.new(plugin_target, config_json, resolve_task_ignore_errors(task, vars_context),
        PluginManager.simple_plugin_name(task.module_name),
        PluginManager.become_needed?(become, become_user, step_conn.become_baseline_user) ? become_user : nil,
        substituted_params, substituted_become_flags, substituted_become_method)
    end

    # A static legacy action:/local_action: directive's module deprecation
    # prints only when the task actually runs, after its keywords
    # post-validate and ahead of arg finalization - real resolves the
    # directive's module lazily per host, so an unreached or when:-skipped
    # task stays silent and a reached one prints under its own TASK banner
    # (issue #3195). ResultDisplay's dedupe keeps a loop/host repeat to one
    # block per distinct Origin.
    private def emit_directive_module_deprecation(task : Task) : Nil
      if spelling = task.directive_deprecation_spelling
        ResultDisplay.emit_module_redirect_deprecation(spelling, task.directive_deprecation_origin, task.collection_scope)
      end
    end

    # Run one attempt of a task (when: check + param substitution + action
    # plugin + module execution). Returns nil if the when: condition skipped
    # it (the skipped counter is already updated in that case).
    # Runtime resolution of a templated action:/local_action: module name
    # (see Task#templated_action): substitute the whole free-form string,
    # take the first token as the module name (FQCN-resolved the same as
    # parse time), re-parse the rest as that module's params. Returns a
    # shallow copy - Task is shared across hosts and loop iterations, so
    # the resolved name/params must never be written back onto it. A
    # resolution failure raises (caught by the caller's "finalization of
    # task args failed" rescue) as one clean failed task - Ansible's
    # own "couldn't resolve module/action 'x'" verdict for a templated
    # name that renders to something unknown.
    # ansible-core renders a templated action's module name during task
    # post-validation, so a top-level fact read inside it deprecates with
    # the directive's own VALUE token as Origin - live-verified against
    # 2.21.6: `action: "{{ ansible_pkg_mgr }}"` reports that value's
    # opening quote, and the mapping form the `module:` value (galexrt.ntp,
    # issue #988). Registered as the fiber's templated-param site - the
    # same mechanism a task arg's fact read uses, with the same
    # one-block-per-operation dedupe (two tasks each naming a fact get one
    # block each, a looped action one for all its items).
    private def resolve_templated_action(task : Task, substitutor : VarSubstitutor) : Task
      raw = task.templated_action || return task

      rendered = with_templated_action_param_site(task, raw) { substitutor.substitute(raw).strip }
      tokens = rendered.split(/\s+/, 2)
      raw_name = tokens[0]
      # Real resolves the rendered name through the task's own collection
      # scope, exactly as it does for an untemplated action name - so a
      # collection playbook's `action: "{{ x }}"` reaching a module only
      # the playbook-adjacent tree ships resolves there too (issue #2826).
      # The scope is recorded at parse time (Task#collection_scope).
      resolved = PlaybookParser.resolve_module_name(raw_name, task.collection_scope, source_root)
      # A name answered only by a collection module FILE has no native
      # plugin to resolve to, exactly like the parse-time flow: leaving the
      # name unresolved is not an error when a source can run it, and the
      # copy is then marked unavailable so the py_module dispatch below
      # runs that file. Nil only when nothing can run the name at all.
      unless resolved
        source = PythonModuleRunner.find_source(PythonModuleRunner.short_name(raw_name), task.role_path, source_root) ||
                 PythonModuleRunner.collection_source(raw_name, task.collection_scope, source_root)
        raise "couldn't resolve module/action '#{raw_name}'" unless source
      end

      rest = tokens[1]?
      parsed = rest && !rest.strip.empty? ? PlaybookParser.parse_free_form_params(rest, resolved || raw_name) : Hash(String, String).new
      # A sibling args: dict was already merged into task.params at parse
      # time - same precedence as the non-templated flow, args: win over
      # free-form k=v keys.
      merged = task.params.dup
      parsed.each { |key, value| merged[key] = value unless merged.has_key?(key) }

      resolved_task = task.dup
      resolved_task.module_name = resolved || raw_name
      # Set explicitly rather than inherited from the dup: a templated
      # action task carries no unavailable_module at parse time (its name
      # was not known yet), and every skip/py_module decision downstream is
      # keyed off this flag.
      resolved_task.unavailable_module = resolved ? nil : raw_name
      resolved_task.action_name = raw_name
      resolved_task.params = merged
      # The copy is what every post-resolution display/register decision
      # downstream of execute_task_once must see as the module - the
      # shared original keeps the as-written template text.
      resolved_task.resolved_templated_name = resolved || raw_name
      resolved_task
    end

    private def with_templated_action_param_site(task : Task, raw : String, & : -> T) : T forall T
      site = task.templated_action_site
      return yield unless site
      key, line, col = site
      origin = task.source_file.try { |path| ErrorBlock.origin_context(path, line, col) }
      VarSubstitutor.set_current_task_param(task.source_file, line, key, raw, origin)
      begin
        yield
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # ansible-core's linear strategy renders a task's action: field once in
    # the MAIN process, before it sends the task-start callback: that render
    # decides whether the action is `meta:` or a BYPASS_HOST_LOOP action
    # plugin, and an undefined variable in it is swallowed (`except
    # AnsibleUndefinedVariable: pass`). Running outside the task's own
    # DeferredWarningContext, a top-level fact read inside it prints its
    # deprecation immediately - ABOVE the "TASK [...]" banner, and whether
    # or not a `when:` later skips the task. AlbanAndrieu.ansible_jenkins_slave
    # in check mode showed both halves: every `action: "{{ ansible_pkg_mgr }}
    # ..."` install task printed a block above its banner, including the two
    # whose `jenkins_jdk8_enable: false` clause skipped them (issue #1356,
    # live-verified against 2.21.6). The per-Origin record keeps the later
    # post-validation render of the same field from printing a second block,
    # so a task that really runs still gets exactly one.
    private def render_strategy_action_reads(task : Task, host : Host?) : Nil
      raw = task.templated_action
      return unless raw && host
      vars_context = begin
        build_vars_context(task, host)
      rescue ex
        # A task whose own `vars:` cannot render fails at execution; the
        # strategy render only ever contributes a deprecation, never a
        # verdict, so nothing is lost by leaving a render failure to that
        # path. Anything else is a bug and must propagate.
        raise ex unless render_failure?(ex)
        return
      end
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      with_templated_action_param_site(task, raw) do
        begin
          substitutor.substitute(raw)
        rescue ex
          # real's `except AnsibleUndefinedVariable: pass`: a loop-dependent
          # action template never resolves here, but every fact read made
          # before the failure already printed its block. Other render
          # failures are left to the execution path; bugs propagate.
          raise ex unless render_failure?(ex)
        end
      end
    end

    # ansible coerces the templated async:/poll: value with int(), so a
    # templated bool (async: "{{ not ansible_check_mode }}") arrives as
    # int(True)=1 / int(False)=0 rather than an unparseable "True" string
    # - and a 0 async: means synchronous. The substituted text carries
    # Crystal's Bool#to_s capitalization ("True"/"False"), so match it
    # case-insensitively alongside plain integers; poll: 0 (fire and
    # forget) stays a legal 0, only the async: consumer treats 0 as off.
    private def substitute_async_value(text : String) : Int32?
      stripped = text.strip
      case stripped.downcase
      when "true"  then 1
      when "false" then 0
      else              stripped.to_i?
      end
    end

    # The task's resolved async: seconds for a dispatch - the literal value
    # the parser kept, else its templated text rendered per host. Real's
    # post_validate converts async_val before the action plugin runs, so an
    # unresolvable reference inside it is a KEYWORD failure, not a module
    # one (live-verified vs 2.21.6: "Error processing keyword 'async_val':
    # 'x' is undefined"). The internal keyword name is async_val, not the
    # YAML spelling async.
    private def resolve_async_keyword(task : Task, substitutor : VarSubstitutor) : Int32?
      resolved = task.async_seconds
      if resolved.nil? && (raw = task.async_raw)
        begin
          resolved = substitute_async_value(substitutor.substitute(raw, strict: true))
        rescue ex
          raise ex unless keyword_render_failure?(ex)
          # The YAML keyword is spelled async:, but real's Task field (and
          # therefore the failure text) calls it async_val.
          raise task_keyword_error("async_val", ex, keyword_value_origin(task, "async"))
        end
      end
      resolved
    end

    # Modules real executes WITHOUT its python interpreter machinery: the
    # raw and script action plugins hand their payload straight to the
    # connection's shell, so no interpreter is resolved for them and a
    # missing interpreter cannot fail them. command and shell look like
    # they belong here but do NOT: their action plugins are thin
    # wrappers around _execute_module('ansible.legacy.command'/'shell'),
    # so the payload really is python and a missing interpreter fails
    # both of them (live-verified vs 2.21.6 on a `connection: local`
    # task and over ssh: identical interpreter-not-found block as any
    # other module). Every other module reaching this dispatch is a
    # python-module run as far as the interpreter question goes.
    #
    # Matched against `action_name || module_name`: a raw: task's
    # module_name is its alias-resolution target (ansible.builtin.shell),
    # so only the as-written action name identifies it.
    NO_INTERPRETER_MODULES = Set{
      "raw", "ansible.builtin.raw", "ansible.legacy.raw",
      "script", "ansible.builtin.script", "ansible.legacy.script",
    }

    # The synthesized result for a module task whose resolved interpreter
    # is missing on the machine that would run it, or nil when the task
    # would have run (real included). Resolution follows module_common's
    # _get_shebang: the ansible_python_interpreter var wins when defined
    # (an "auto*" value re-enters discovery, i.e. consults the gathered
    # discovered_interpreter_python fact next), otherwise that fact,
    # otherwise real would run discovery through the connection and
    # succeed - so no interpreter means no failure here. Delegated tasks
    # return nil (see the dispatch-site comment).
    #
    # krikri's own modules are compiled binaries that never run python,
    # so without this check a task whose interpreter path is absent ran
    # fine where real died with rc 127 and a non-JSON stdout, which its
    # action layer reports as the module-interpreter-not-found action
    # failure (issue #374 for a `connection: local` task, issue #1646's
    # t_woerner.ipareplica for the same shape over ssh). The local case
    # checks this machine's filesystem; the remote case asks the target
    # over one cached ssh round trip, since an explicitly configured
    # path is exactly the case where the interpreter can be absent from
    # the host doing the work.
    private def interpreter_missing_result(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : JSON::Any?
      return nil unless exec_host == host
      return nil if NO_INTERPRETER_MODULES.includes?(task.action_name || task.module_name)
      return nil if PluginManager.controller_only?(task.module_name)

      configured : String? = nil
      if vars_context.has_key?("ansible_python_interpreter")
        if raw = vars_context["ansible_python_interpreter"]?
          begin
            configured = render_task_var_value(raw, vars_context, host.name).as_s?
          rescue UndefinedVariableError
            # An unrenderable interpreter var fails real's module run
            # through its own templating error later, not through this
            # check - leave the task to the ordinary dispatch.
            configured = nil
          end
        end
      else
        configured = AnsibleConfig.python_interpreter_setting
      end

      # A YAML null (or an omit-rendered value, both carried as the
      # sentinel) is not an interpreter real would run anything under:
      # _get_shebang's falsy value re-enters discovery, so the task runs.
      explicit = configured
      explicit = nil if explicit.try { |value| value == Krikri::NONE_SENTINEL || Krikri.python_interpreter_discovery_mode?(value) }
      # A module source this engine runs as python (a role-private or
      # playbook-adjacent library/ file) is launched by real through its
      # OWN interpreter line, which beats both the discovery fact and
      # ansible_python_interpreter unless that line names a `python`
      # interpreter - module_common's _get_shebang (see
      # PythonModuleRunner.shebang_launch_text for the resolution).
      shebang_launch = module_shebang_launch(task, vars_context)
      interpreter = shebang_launch || explicit || vars_context["discovered_interpreter_python"]?.try(&.as_s?)
      return nil unless interpreter && !interpreter.empty?

      if PluginManager.remote_execution?(task.module_name, exec_host, vars_context, context_first: exec_host == host)
        # The discovered fact came from a probe that ran ON the target,
        # so only an interpreter named off the target - a configured
        # path, or the module source's own interpreter line - can be
        # missing there.
        return nil unless explicit || shebang_launch
        missing, dash_shell = remote_interpreter_probe(exec_host, vars_context, interpreter)
        return nil unless missing
        module_stderr, module_stdout = InterpreterNotFound.capture(interpreter, exec_host.connection_host, dash_shell)
      else
        return nil unless FactsGatherer.interpreter_missing?(interpreter)
        module_stderr, module_stdout = InterpreterNotFound.capture(interpreter, nil, false)
      end

      interpreter_not_found_result(interpreter, module_stderr, module_stdout)
    end

    # Real's action raises the deserialization AnsibleError when the
    # interpreter's output is not module JSON - the fatal payload below is
    # its exact result_dict (live-captured, issue #374), with the
    # _ansible_* markers driving the [ERROR] block's three-link action
    # chain in ResultDisplay (whose wording comes from the same
    # InterpreterNotFound helpers).
    private def interpreter_not_found_result(interpreter : String, module_stderr : String, module_stdout : String) : JSON::Any
      result = JSON.parse({
        "changed"                      => false,
        "failed"                       => true,
        "module_stderr"                => module_stderr,
        "module_stdout"                => module_stdout,
        "msg"                          => InterpreterNotFound.message(interpreter),
        "rc"                           => 127,
        "_ansible_action_level"        => true,
        "_ansible_error_detail"        => InterpreterNotFound.action_failure_detail(interpreter),
        "_ansible_interpreter_missing" => interpreter,
      }.to_json)
      Krikri.mark_failed_key_order(result, FAILED_KEY_ORDER_MSG_FIRST)
      result
    end

    # Whether this task's module is one of Ansible's PowerShell modules
    # (`#!powershell` payloads) that this engine has no payload for. Every
    # one of them is a `win_*` name: the bare builtin spellings that
    # redirect to ansible.windows, the ansible.windows/community.windows
    # FQCNs, and the legacy short forms. An implemented `win_*` plugin would
    # have no unavailable_module and keep its own dispatch.
    private def powershell_module?(task : Task) : Bool
      name = task.unavailable_module || return false
      PythonModuleRunner.short_name(name).starts_with?("win_")
    end

    # The interpreter real launches a PowerShell module payload under, per
    # module_common's _get_shebang: a `#!powershell` module's interpreter
    # name is "pwsh", so the ansible_pwsh_interpreter var wins when it is
    # defined and nothing else does - pwsh has no discovery path, so an
    # empty (or omit-rendered) value falls through to the posix platform
    # default /usr/bin/pwsh. Returns nil when this task's module is not a
    # PowerShell one.
    private def powershell_interpreter(task : Task, vars_context : Hash(String, JSON::Any), host : Host) : String?
      return nil unless powershell_module?(task)

      configured = nil
      if raw = vars_context["ansible_pwsh_interpreter"]?
        begin
          configured = render_task_var_value(raw, vars_context, host.name).as_s?
        rescue UndefinedVariableError
          # Same as the python branch: an unrenderable interpreter var
          # fails real's module run through its own templating error, not
          # through this check.
          configured = nil
        end
      end
      return "/usr/bin/pwsh" if configured.nil? || configured.empty? || configured == Krikri::NONE_SENTINEL

      configured
    end

    # The interpreter-not-found failure for a module this engine has no
    # payload for but real DOES run: a PowerShell module. krikri ships no
    # PowerShell module set (KNOWN_MISSING's no-Windows non-goal), so
    # without this a `win_shell:` task skipped as an unported module where
    # real launches the payload through the target's pwsh and, when that
    # interpreter is absent, FAILS the task (issue #2443:
    # P4T12ICK.ludus_ar_windows' `win_shell: Uninstall-WindowsFeature` on
    # rocky - real rc=2, krikri skipped it, ran on to a later task and
    # exited 4). A target that DOES have the interpreter keeps the
    # ordinary unavailable-module path: real would then run PowerShell
    # code this engine cannot.
    private def powershell_interpreter_missing_result(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      return nil unless exec_host == host
      interpreter = powershell_interpreter(task, vars_context, host) || return nil

      if PluginManager.remote_execution?(task.module_name, exec_host, vars_context, context_first: exec_host == host)
        missing, dash_shell = remote_interpreter_probe(exec_host, vars_context, interpreter)
        return nil unless missing
        module_stderr, module_stdout = InterpreterNotFound.capture(interpreter, exec_host.connection_host, dash_shell)
      else
        return nil unless FactsGatherer.interpreter_missing?(interpreter)
        module_stderr, module_stdout = InterpreterNotFound.capture(interpreter, nil, false)
      end

      interpreter_not_found_result(interpreter, module_stderr, module_stdout)
    end

    # The interpreter line of the module SOURCE this task would run
    # through py_module, resolved the way real launches it, or nil when
    # the task runs no such source or the line says nothing real's
    # discovery path would not (see
    # PythonModuleRunner.shebang_launch_text).
    #
    # Real's shell command puts that text and the payload path through
    # one shell word list (ShellBase.build_module_command's shlex.join),
    # so a line carrying ARGUMENTS - `#!/usr/bin/env python3`, the shape
    # bodsch.syslog_ng's own library/syslog_cmd.py has - ships as the
    # single quoted word `'/usr/bin/env python3' <payload>`: the target's
    # sh can exec neither that path nor that command and answers
    # "not found" even where python3 resolves, which real's action layer
    # turns into the module-interpreter-not-found failure (issue #2263,
    # live-verified vs 2.21.6).
    private def module_shebang_launch(task : Task, vars_context : Hash(String, JSON::Any)) : String?
      unavailable = task.unavailable_module || return nil
      # A role's action_plugins/<name>.py wins real's lookup over the
      # library/ placeholder beside it and runs on the CONTROLLER, so no
      # interpreter line is launched for that pair.
      return nil if action_plugin_source_for(task)
      path = PythonModuleRunner.find_source(
        PythonModuleRunner.short_name(unavailable),
        task.role_path,
        source_root
      ) || PythonModuleRunner.collection_source(unavailable, task.collection_scope, source_root) || return nil
      source = begin
        File.read(path)
      rescue IO::Error
        return nil
      end
      shebang_vars = vars_context
      unless shebang_vars.has_key?("ansible_python_interpreter")
        if setting = AnsibleConfig.python_interpreter_setting
          shebang_vars = shebang_vars.dup
          shebang_vars["ansible_python_interpreter"] = JSON::Any.new(setting)
        end
      end
      PythonModuleRunner.shebang_launch_text(source, shebang_vars)
    end

    # Whether *task* runs the fact gatherer (setup and its gather_facts
    # action wrapper). Deliberately the 2.21-accepted short names rather
    # than ArgspecValidator::FACTS_MODULE_NAMES: that list also matches the
    # pre-2.21 `facts` alias (removed with a refusal in 2.21) and spells
    # FQCNs for its full-name lookup, while the executor sites compare the
    # short spelling after splitting the collection prefix.
    private def facts_module_task?(task : Task) : Bool
      short = task.module_name.split(".").last
      short == "setup" || short == "gather_facts"
    end

    # A facts module's `ansible_env` reports the ssh session it ran in: real's
    # shell chain leaves the module interpreter in `_`, and the `ssh -tt` pty
    # sshd allocated is SSH_TTY (issue #2302). The implicit gather marks its
    # own payload (executor_facts_register), and an EXPLICIT setup: task has
    # to be marked here or its fact dump is missing exactly those two entries
    # (issue #2379: tcharl.ansible_nameserver's `debug: var: <setup result>`
    # printed a `_` naming this engine's plugin binary and no SSH_TTY at all).
    private def add_facts_ssh_session_markers(params : Hash(String, String), task : Task, vars : Hash(String, JSON::Any)) : Nil
      return unless facts_module_task?(task)
      FactsGatherer.add_ssh_session_markers(params, SSHUnreachableMsg.pipelining_enabled?(vars))
    end

    private def execute_task_once(
      task : Task,
      host : Host,
      vars_context : Hash(String, JSON::Any),
      item_label : String? = nil,
      exec_host : Host = host,
      shared : VarSubstitutor? = nil,
      defer_loop_stats : Bool = false,
      loop_item : JSON::Any? = nil,
      loop_index : Int32? = nil,
      defer_when_chain : Bool = false,
      when_passed : Bool = false,
    ) : JSON::Any?
      substitutor = shared || VarSubstitutor.new(vars: vars_context, host_name: host.name)

      # Ansible post-validates the play context - which carries this task's
      # own or its parent block's become_user: - BEFORE it evaluates `when:`
      # (executor/task_executor.py's _execute), so a fact read templating
      # that keyword prints its deprecation block ahead of the condition's
      # own. A conditional that then skips the task keeps that block and
      # only drops the keyword ERROR a failing render raised
      # (live-verified vs ansible-core 2.21.6, issue #1414). Render the
      # keyword here for that ordering, reusing the value (or reporting the
      # error) below instead of templating it a second time.
      #
      # become: is part of that same pre-conditional pass, so a task the
      # conditional then skips still prints the deprecation its become:
      # template tripped - geerlingguy.homebrew's block-level
      # `become: "{{ (homebrew_user != ansible_user_id) | bool }}"` does it
      # for every skipped task in the block (issue #1845, live-verified vs
      # 2.21.6). PlayContext declares become: before become_user:, so it is
      # rendered first to keep a both-templated task's blocks in that order.
      pre_become_flag_done, pre_become_flag_error, pre_become_user, pre_become_user_done, pre_become_user_error =
        pre_render_become_keywords(task, host, vars_context, substitutor)

      begin
        return nil unless when_passed || when_passes?(task, vars_context, host, item_label, shared: substitutor, defer_stats: defer_loop_stats, defer_unavailable_module: true)
      rescue ex : WhenEvaluationError
        # Returning a real `failed: true` result here (not swallowing
        # and returning `false`/nil) lets it flow through the exact same
        # pipeline a normal task failure does: the solo caller passes it
        # to `finish_single_task` (register/notify/display/stats/halt,
        # ignore_errors: and all), and - critically - a LOOPED caller
        # collects it into `finish_looped_task`'s per-item results array,
        # so a looped when: failure correctly aggregates to `failed=1`
        # in the recap (matching Ansible's "One or more items
        # failed"), not `skipped=1` the way silently returning nil here
        # used to.
        #
        # ansible-core 2.19.11 prints the [ERROR] chain block BEFORE
        # the fatal line (see emit_when_error_chain) - here, at catch
        # time, so it precedes whatever the pipeline prints. A looped
        # caller (defer_when_chain) defers instead: every failing item
        # raises through this same rescue, but ansible prints each
        # item's block immediately before THAT item's failed line, in
        # iteration order - finish_looped_task emits it there off the
        # result's (already per-item-origin-decorated) msg. The chain
        # dedups identical repeats only.
        unless defer_when_chain
          # A when:-failure is recorded before ansible post-validates
          # no_log:, so a `no_log:` templating to omit makes real's callback
          # die exporting the result: nothing reaches the console but the
          # export failure's dispatch warning - no chain, no FAILED! line,
          # and none of the clause's own deprecations either (issue #2378).
          # The pipeline display (ResultDisplay) prints that warning.
          unless no_log_renders_omit?(task, vars_context)
            # The clause's own fact reads print before the [ERROR] chain -
            # real's exception rendering follows the deprecations.
            ResultDisplay.replay_open_task_deprecation_capture
            emit_when_error_chain(task, ex.message || "", host, loop_item: loop_item, loop_index: loop_index, cause_text: ex.cause_text)
          end
        end
        result = when_error_result(ex, task, host, loop_item: loop_item, loop_index: loop_index, pre_keyword_failure: true)
        # Marked here, where the live vars can tell a real omit from a
        # defined falsy no_log: only the former's export crashes real's
        # callback (see ResultDisplay.mark_callback_export). A looped
        # caller's per-item display is not this path (defer_when_chain).
        unless defer_when_chain
          return Krikri::ResultDisplay.mark_callback_export(result, no_log_renders_omit?(task, vars_context))
        end
        return result
      end

      # A delegated task's CONNECTION is the delegated host's, not the
      # origin's: everything from the connection-plugin check below through
      # the plugin dispatch must resolve against the delegate (see
      # delegated_dispatch_vars). Param templating above and the
      # when:/failed_when: evaluation below keep the ORIGIN's context -
      # ansible templates a delegated task's args against the task's own
      # (origin) vars and books the result on the origin host.
      dispatch_vars = exec_host == host ? vars_context : delegated_dispatch_vars(task, host, exec_host, vars_context)

      # ansible post-validates PlayContext right after `when:` and before
      # the connection plugin resolves, so this keyword failure wins over
      # the unresolvable-connection one below. Loop items each get their
      # own attempt, matching real's per-item failure lines (issue #1419).
      begin
        check_task_connection_password(task, host, vars_context, substitutor)
      rescue ex : ConnectionKeywordError
        return keyword_failure_json(ex, task)
      end

      # Ansible resolves the task's effective connection type through
      # its plugin loader right after the when: evaluates and BEFORE the
      # module ever runs, failing the task with "Task failed: the
      # connection plugin 'X' was not found" when nothing resolves -
      # including a case-mismatched spelling ("Local"/"Podman", the
      # loader's name match is case-sensitive) and any FQCN that names no
      # real connection plugin (community.grafana.grafana is a module
      # namespace only). vars_context already carries the merged value
      # (inventory/host vars, or this ONE task's own `connection:`
      # override - see build_vars_context). Previously ANY non-"local"
      # value silently fell back to SSH: an unresolvable connection
      # turned into a bogus UNREACHABLE ("Failed to connect to the host
      # via ssh") instead of Ansible's one clean failed task.
      if (conn_type = dispatch_vars["ansible_connection"]?.try(&.as_s?)) &&
         PluginManager.connection_plugin_not_found?(conn_type, PluginManager.playbook_dir_from(dispatch_vars))
        if failure = connection_keyword_failure(task, host, vars_context)
          return failure
        end
        return apply_changed_failed_when(task, JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => "Task failed: the connection plugin '#{conn_type}' was not found",
        }.to_json), vars_context, host)
      end

      # A name Ansible WOULD resolve to a Python connection plugin is not a
      # not-found case, but this engine still cannot run the plugin's
      # transport. Fail the task instead of quietly running it over SSH or
      # local: that substitution is what made an SSM-style plugin ssh to
      # its `ansible_host=<instance id>` and report a bogus UNREACHABLE
      # (issue #1541), and it is never what the plugin's author wrote
      # (issue #1658).
      if (conn_type = dispatch_vars["ansible_connection"]?.try(&.as_s?)) &&
         PluginManager.connection_plugin_unsupported?(conn_type, PluginManager.playbook_dir_from(dispatch_vars))
        return apply_changed_failed_when(task, JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => PluginManager.connection_plugin_execution_failure(conn_type),
        }.to_json), vars_context, host)
      end

      # Same keyword-first ordering as prepare_batch_step (see
      # resolve_become_user_or_failure). task.become_user itself is never
      # mutated here, since Task is shared/reused across hosts and loop
      # iterations.
      state = validate_pre_arg_keywords(task, host, vars_context, substitutor,
        pre_become_flag_done, pre_become_flag_error, pre_become_user, pre_become_user_done, pre_become_user_error,
        resolve_become_extras: false,
        notify_cache: loop_item.nil? && loop_index.nil?,
        fail_unresolvable_directive: true,
        resolve_action_name: true)
      return state if state.is_a?(JSON::Any)
      substituted_become_user = state.become_user
      substituted_env = state.environment
      task = state.task
      substituted_params = state.params

      # A reached task-level import_playbook (issue #762) fails here
      # instead of skipping below: ansible-core's module loader RESOLVES
      # the action to the doc-only stub (lib/ansible/modules/
      # import_playbook.py) and the base action plugin's _execute_module
      # dies on its shebang check, raising a controller-side AnsibleError
      # - a per-task failure honoring ignore_errors:, not the graceful
      # skip other unported modules take. Like them it fails only AFTER
      # arg finalization (real resolves the module after the args
      # finalize), and it never registers in reachable_unavailable_
      # modules - the failure is the task's own, not the engine-limit
      # exit-4 accounting.
      if task.unavailable_import_playbook? && python_module_source_for(task).nil?
        # A free-form string arg is refused before the stub module runs
        # (issue #2782) - see import_playbook_raw_params_failure.
        return import_playbook_raw_params_failure(task) if import_playbook_raw_params_failure?(task)
        return import_playbook_missing_interpreter_failure(task)
      end

      # A PowerShell module (`win_*`) whose interpreter the target lacks
      # fails HERE for the same reason, and before the unavailable-module
      # skip below: real RESOLVES such a module (this engine just ships no
      # PowerShell payload for it) and launches it under
      # ansible_pwsh_interpreter, so a target without pwsh answers with the
      # module-interpreter-not-found action failure instead of skipping
      # (issue #2443).
      if failure = powershell_interpreter_missing_result(task, host, exec_host, vars_context)
        return apply_changed_failed_when(task, failure, vars_context, host)
      end

      # A genuinely-reached unavailable module whose when: passed and whose
      # arg finalization was clean skips HERE, not inside when_passes? -
      # ansible's order is when: -> arg finalization -> module resolution
      # for a RESOLVABLE module, so an undefined variable in the args had
      # to fail above (see when_passes?'s defer_unavailable_module comment)
      # before this skip could happen; a definitively-unresolvable mapping
      # module is the 2.19.11-observed exception (module resolved before
      # arg templating) handled by the guard above. Same bookkeeping
      # when_passes? would have performed.
      if task.unavailable_module && python_module_source_for(task).nil? && import_gate_source_for(task, vars_context).nil?
        # The exit-4 accounting for an unported module registers HERE,
        # after arg finalization succeeded (and only for a module that will
        # NOT run - a role-private library/ source dispatches below and is
        # not "unavailable" in the engine-limit sense): real resolves a
        # task's module only after its args finalize, so a task that failed
        # finalization on an undefined variable never reached the module at
        # all - its failure is the task's own (rc=2), not the engine-limit
        # exit-4 (round 5460184, CiscoUcs.ucs: the looped ucs_timezone
        # tasks carry `hostname: "{{ ucs_hostname }}"` with that var
        # undefined, and the registration used to happen back in
        # when_passes?, before this point). The Set dedups the looped
        # path's per-item registrations.
        register_unavailable_module(task, vars_context)
        # A LOOPED caller (defer_loop_stats) must not print or book-keep
        # here: its "skipping:" line has to print from finish_looped_task in
        # iteration order (executed items and when:-false skips all display
        # there), and the caller's nil detection performs the perform_skip
        # bookkeeping itself with the loop item bound (round 5460184).
        return nil if defer_loop_stats
        perform_skip(task, host, item_label, defer_stats: defer_loop_stats, defer_display: false, item: nil, vars_context: vars_context)
        return nil
      end

      # `timeout:` - the task's wall-clock limit (ansible-core's
      # TASK_TIMEOUT alarm around handler.run). Resolved at the same point
      # real's post_validate converts it: after `when:` and arg
      # finalization, but BEFORE the action plugin runs (live-verified vs
      # 2.19.11: a pause: task with an out-of-range or non-convertible
      # timeout fails with NO "Pausing for ..." console line). The
      # deadline then covers the ACTION PLUGIN too - real's alarm wraps
      # all of handler.run (ansible/executor/task_executor.py), not just
      # the module dispatch - and the module dispatch below inherits
      # whatever budget the action stage did not spend. async: tasks
      # keep NO deadline: real's alarm only wraps the fire-and-forget
      # dispatch itself (the handler returns the job id immediately), so
      # the detached job stays governed by `async:` alone.
      task_timeout, timeout_failure = resolve_task_timeout(task, substitutor)
      if timeout_failure
        return timeout_failure
      end
      task_deadline = task_timeout ? Time.instant + task_timeout.seconds : nil

      # ansible resolves templated async:/poll: per host in the task's
      # post_validate, i.e. before the action plugin runs, so the parser
      # leaves those as raw text; without resolving them here a task like
      # async: "{{ n }}" silently ran synchronously and never printed the
      # ASYNC POLL/OK lines. The position also matters for the ACTION
      # PLUGIN: ActionBase.run's async refusal reads the RESOLVED value,
      # so a debug:/assert:/... task with a templated async: has to carry
      # it before the dispatch below (issue #2790). The shared Task is
      # never mutated (vars are per host) - a shallow copy carries the
      # resolved values into the dispatch below.
      resolved_async = begin
        resolve_async_keyword(task, substitutor)
      rescue ex : TaskKeywordError
        return keyword_failure_json(ex, task)
      end
      resolved_poll = task.poll_seconds
      if resolved_poll.nil? && (raw_poll = task.poll_raw)
        begin
          resolved_poll = substitute_async_value(substitutor.substitute(raw_poll, strict: true))
        rescue ex
          raise ex unless keyword_render_failure?(ex)
          return keyword_failure_json(task_keyword_error("poll", ex), task)
        end
      end
      if resolved_async && (resolved_async != task.async_seconds || resolved_poll != task.poll_seconds)
        task = task.dup
        task.async_seconds = resolved_async
        task.poll_seconds = resolved_poll
      end

      # Ansible's copy action plugin rejects its internal parameters before
      # any action-level argument validation.
      if violation = copy_internal_param_failure(task, substituted_params)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end

      # Action-only directives (debug/assert/fail/pause/script/... and
      # group_by) are validated by Ansible's ACTION PLUGIN, before any
      # action runs - this pre-action hook handles exactly those; the
      # post-action hook below handles every module-level spec. Placed
      # before the controller-side pseudo-module branches (group_by)
      # so their action-level "Invalid options" check is not preempted.
      if violation = argspec_validation_result(task, substituted_params, vars_context, action_level_only: true, check_mode: resolve_task_check_mode(task, vars_context), task_environment: substituted_env)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end

      if task.module_name == "ansible.builtin.reboot"
        result = execute_reboot(substituted_params, exec_host, dispatch_vars, resolve_task_check_mode(task, dispatch_vars), task, substitutor, host, context_first: true)
        return apply_changed_failed_when(task, result, vars_context, host)
      end

      if task.module_name == "ansible.builtin.group_by"
        result = execute_group_by(substituted_params, host)
        # group_by mutates the shared Inventory directly (it never reaches
        # the action-plugin dispatch that calls
        # bump_hv_generation_for_add_host), and group membership feeds the
        # `groups`/`hostvars` magic vars - without this a same-play
        # `groups['<new group>']` read keeps the snapshot taken before the
        # first group_by, where real exposes the group immediately
        # (live-verified vs 2.21.6).
        @hv_generation += 1
        return apply_changed_failed_when(task, result, vars_context, host)
      end

      if task.module_name == "ansible.builtin.set_stats"
        result = execute_set_stats(substituted_params, host, vars_context)
        return apply_changed_failed_when(task, result, vars_context, host)
      end

      warn_groupby_storage(task)
      warn_markup_storage(task)
      substituted_params = resolve_role_relative_src(task, substituted_params)
      # Ansible's copy ACTION plugin rejects src+content together before
      # the src file is looked up - live-verified ordering, see
      # ArgspecValidator's module comment. copy's internal-parameter check
      # already ran above, before its required chain.
      if violation = copy_src_content_conflict(task, substituted_params)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end
      if violation = copy_literal_type_failure(task, substituted_params)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end
      copied = inline_copy_source_content(task, substituted_params, exec_host, dispatch_vars, context_first: true, substitutor: substitutor)
      if copied.is_a?(JSON::Any)
        return apply_changed_failed_when(task, copied, vars_context, host)
      end
      substituted_params = copied
      # Ansible's dest expand crash fires only after the src lookup succeeded
      # (inline_copy_source_content above) - the last of copy.py's
      # non-string-literal crash points, see copy_literal_type_failure.
      if violation = copy_dest_expand_failure(task, substituted_params)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end
      # Ansible's unarchive/assemble action plugins crash on non-string
      # literal args at their own controller-side touch points, before
      # the src staging paths could leak the marker into a message or
      # upload path - see unarchive_assemble_literal_type_failure.
      if violation = unarchive_assemble_literal_type_failure(task, substituted_params)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end
      staged = stage_controller_side_src(task, substituted_params, exec_host, dispatch_vars, context_first: true)
      if staged.is_a?(JSON::Any)
        return apply_changed_failed_when(task, staged, vars_context, host)
      end
      substituted_params = staged
      # Ansible's assemble action expands the destination's user path itself
      # after the fragments are staged and before the copy module ever
      # validates anything - so a non-string literal dest crashes the
      # action instead of failing the copy spec. See
      # assemble_dest_expand_failure.
      if violation = assemble_dest_expand_failure(task, substituted_params)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end

      # Ansible's add_host: the groups failure (action stage) and the
      # inventory.add_host name crash (result-processing stage, which
      # aborts the whole run) - see add_host_literal_type_failure.
      if violation = add_host_literal_type_failure(task, substituted_params, host, vars_context, substitutor)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end

      # Ansible validates the become: keyword before any action plugin runs,
      # so a non-boolean templated become: fails debug: and the other
      # controller-side actions too (issue #143). The value also rides into
      # the dispatch: real's action plugin reads play_context.become
      # (synchronize derives its remote rsync's --rsync-path from it).
      task_become = begin
        resolve_task_become(task, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end

      # Real builds a shell plugin for every task's connection before the
      # action plugin is even resolved (ansible/plugins/connection/
      # __init__.py -> get_shell_plugin), so an ansible_shell_type naming
      # no plugin fails the task - a debug: task included, since it makes
      # a connection too - while arg finalization's failure above still
      # comes first. This engine's modules are compiled binaries exec'd
      # directly, so there is no shell plugin layer and the value used to
      # be silently ignored (issue #2879). Deliberately NOT routed through
      # apply_changed_failed_when: real raises before a result exists, so
      # `failed_when: false` cannot rescue it (verified 2.21.6) while
      # `ignore_errors: true` still can.
      if message = shell_plugin_failure_message(dispatch_vars)
        return JSON.parse({"changed" => false, "failed" => true, "msg" => message}.to_json)
      end

      # The gather_facts action's own `parallel:` conversion runs inside the
      # action plugin, i.e. after the become: keyword check and before any
      # fact module - see gather_facts_parallel_failure.
      if violation = gather_facts_parallel_failure(task, substituted_params, vars_context)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end

      # The gather_facts action's FACTS_MODULES resolution: a configured
      # module that names nothing fails the task here, where real's action
      # discovers it while dispatching the list (see
      # gather_facts_modules_failure).
      if violation = gather_facts_modules_failure(task, substituted_params, vars_context)
        return apply_changed_failed_when(task, violation, vars_context, host)
      end

      if ActionPluginManager.has_action_plugin?(task.module_name) && !python_action_plugin_task?(task)
        # task_host is the TASK's own host, passed only when delegate_to: is
        # in play (exec_host above is the delegate-resolved endpoint) - see
        # prepare_batch_step's identical call for why. A plain remote task
        # (no delegate_to:) must NOT hit synchronize's dest_is_local branch:
        # that dispatched the module binary onto the target host, where a
        # pull-mode dest: pointing into the controller failed rsync's mkdir
        # (softasap.sa-vpn-softether round 2300304).
        action_result = execute_action_with_deadline(task_deadline) do
          ActionPluginManager.execute_action(
            task.module_name,
            substituted_params,
            vars_context,
            exec_host,
            @inventory,
            task.delegate_to ? host : nil,
            resolve_task_check_mode(task, vars_context),
            task_deadline,
            task.action_name,
            task_source_file: task.source_file,
            task_source_line: task.source_line,
            task_raw_params: task.params,
            become: task_become,
            become_user: substituted_become_user,
            diff_mode: resolve_task_diff_mode(task, vars_context),
            async_seconds: resolved_async
          )
        end
        # The deadline expired during the action stage itself (real's
        # alarm fires inside handler.run, wherever it happens to be).
        if action_result.nil?
          period = task_timeout
          raise "task timeout expiry without a period" unless period
          return task_timeout_result(period)
        end
        emit_assert_that_deprecations(task, substituted_params, action_result, vars_context)

        unless action_result.success?
          result_json = action_plugin_failure_result(task, action_result, host)
          return apply_changed_failed_when(task, result_json, vars_context, host)
        end

        bump_hv_generation_for_add_host(task.module_name)

        if final = action_result.final_result
          if timeout_with_console = action_plugin_timeout_result(final, task_timeout)
            return timeout_with_console
          end
          final = stamp_interpreter_discovery(task, host, exec_host, vars_context, final)
          return apply_changed_failed_when(task, final, vars_context, host)
        end

        if modified_params = action_result.modified_params
          substituted_params = modified_params
        end
      end

      # Whatever of the task's `timeout:` budget the action stage (and
      # the controller-side gates above it) already spent: real's alarm
      # is set ONCE before handler.run and keeps counting through the
      # module dispatch, so the dispatch gets the remainder, not the
      # whole budget again.
      dispatch_timeout = remaining_dispatch_timeout(task_deadline)

      # Same override execute_remote_plugin used to apply to the wire
      # payload only (never to vars_context itself, which stays the
      # controller's own view for when:/changed_when:/failed_when:
      # evaluation) - once a plugin is actually running on the remote,
      # its own internal local-vs-remote logic needs to see itself as
      # local. Deciding it *before* serializing is what lets the config
      # be built exactly once here, the way prepare_batch_step already
      # builds it once for the batch path; this used to serialize, parse,
      # then dup and re-serialize the entire variable context.
      # The same become resolution and validation resolve_become used to
      # perform from inside PluginManager, hoisted to the call site so
      # the config String can be handed straight through without being
      # parsed again. Identical defaults (become_user "root" when become:
      # is set but become_user: isn't) and identical error message -
      # and identical to what prepare_batch_step does for the batch path.
      # Resolved BEFORE build_plugin_config so the wire config's own
      # become: field (async:'s job file resolves it back out via
      # resolve_become) carries the same var-aware verdict the dispatch
      # below uses. Hoisted ahead of the module-level argspec check too:
      # the sudo skip decision below needs the resolved become, and the
      # resolution does not depend on the argspec result.
      become = begin
        resolve_task_become(task, host, vars_context, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end
      become_user = nil

      if become
        candidate = substituted_become_user
        become_user = (candidate.nil? || candidate.empty?) ? "root" : candidate

        unless PluginManager.valid_become_user?(become_user)
          failed = JSON.parse({
            "changed" => false,
            "failed"  => true,
            "msg"     => "become_user #{become_user.inspect} is not a valid username",
          }.to_json)
          return apply_changed_failed_when(task, failed, vars_context, host)
        end
      end
      extras = resolve_become_flags_and_method_or_failure(task, host, vars_context, substitutor)
      return extras if extras.is_a?(JSON::Any)
      substituted_become_flags, substituted_become_method = extras

      # raw: with no `_raw_params` never reaches any argument spec at all -
      # real's raw action crashes/skips before any module-side validation
      # would run (see the helper's own comment). ActionBase.run also
      # refuses async for raw (it never sets _supports_async), and that
      # refusal fires BEFORE raw's own check-mode skip.
      substituted_params = drop_empty_free_form_command(task, substituted_params)
      substituted_params = raw_missing_command_params(task, substituted_params)
      if RAW_MODULES.includes?(task.action_name || task.module_name) &&
         (async_error = raw_async_error(task, vars_context, task.action_name || "raw"))
        # The refusal is an uncaught AnsibleActionFail inside ActionBase.run,
        # so changed_when:/failed_when: never see it.
        return action_failure_result(async_error)
      end
      if raw_skip = raw_check_mode_skip(task, resolve_task_check_mode(task, vars_context))
        return apply_changed_failed_when(task, raw_skip, vars_context, host)
      end
      if raw_failure = raw_missing_raw_params_failure(task, substituted_params, resolve_task_check_mode(task, vars_context))
        # The check-mode skip rides the same pipeline a plugin-produced skip
        # does; the crash escapes before the changed_when/failed_when pass
        # runs in real, so it must bypass it here too.
        return apply_changed_failed_when(task, raw_failure, vars_context, host) if raw_failure["skipped"]?
        return raw_failure
      end

      # Data-driven module argument validation against Ansible's own
      # argument specs (see ArgspecValidator) - the same checks the real
      # module's AnsibleModule init runs, controller-side, before the
      # plugin is dispatched (so a typo'd option fails without any file
      # access, exactly like real). Runs after the action-plugin stage:
      # template's Jinja knobs are consumed there, and copy/template's
      # source content is already inline for the failure dump's checksum.
      # Action-level entries were already handled above.
      #
      # Skipped when the local sudo dispatch is about to fail anyway
      # (issue #498): ansible validates a module's own arguments INSIDE
      # the module, i.e. only after the become escalation has succeeded,
      # so on a controller whose sudo needs a password (and none is
      # configured) a task with an unsupported parameter dies as sudo's
      # "Premature end of stream waiting for become success" failure
      # before any argument validation ever runs. The dispatch below then
      # produces that real-shaped failure via
      # PluginManager.become_premature_end_result. The `sudo -n` probe
      # only runs once the cheaper arms have already singled out a local
      # sudo dispatch with no configured become password.
      goes_remote = PluginManager.remote_execution?(task.module_name, exec_host, dispatch_vars, context_first: true)
      controller_only = PluginManager.controller_only?(task.module_name)
      become_password = Passwords.become(dispatch_vars, host)
      sudo_noninteractive = false
      if !goes_remote && !controller_only && become && become_password.nil? &&
         PluginManager.become_needed?(become, become_user, PluginManager.local_username)
        sudo_noninteractive = become_user ? PluginManager.sudo_noninteractive?(become_user) : false
      end
      unless PluginManager.local_become_would_fail?(!(goes_remote || controller_only), become, become_user, become_password, sudo_noninteractive)
        if violation = argspec_validation_result(task, substituted_params, vars_context, action_level_only: false, check_mode: resolve_task_check_mode(task, vars_context), task_environment: substituted_env)
          # Real validates a module's own arguments INSIDE the module binary
          # on the target - after this connection's first module contact has
          # resolved the interpreter (module_common's _get_shebang gates the
          # payload build on discovery) - so a spec rejection carries the same
          # first-module discovery stamp every other module failure does:
          # `ansible_facts.discovered_interpreter_python` + the discovery
          # warning while discovery is still pending, and the plain
          # `{"changed": false, "msg": ...}` shape once a prior CLEAN module
          # task persisted it (issue #3027, live-verified vs 2.21.6). This
          # engine validates controller-side before the dispatch, so the
          # stamp rides the violation here; stamp_interpreter_discovery's
          # stamp-once / failure-doesn't-persist semantics (#2684) pick
          # exactly the shape real shows.
          return apply_changed_failed_when(task, stamp_interpreter_discovery(task, host, exec_host, vars_context, violation), vars_context, host)
        end
      end

      wire_vars = vars_context
      # A delegated task's module runs under the DELEGATE's interpreter
      # vars in real ansible - that is how `delegate_to: localhost`
      # picks up the implicit localhost's own ansible_python_interpreter
      # (the python ansible itself runs under, issue #1005). Everything
      # else keeps the origin's context (krikri templates a delegated
      # task's params against the origin's vars, and the plugins that
      # read full vars - debug:/assert: - show the origin's).
      if exec_host != host
        wire_vars = vars_context.dup
        INTERPRETER_VAR_KEYS.each do |key|
          if value = dispatch_vars[key]?
            wire_vars[key] = value
          end
        end
      end
      if goes_remote
        wire_vars = dispatch_vars.dup
        wire_vars["ansible_connection"] = JSON::Any.new("local")
      elsif exec_host != host
        # A delegated task that runs LOCALLY still carries the origin's
        # magic ansible_connection in wire_vars (real's task vars keep e.g.
        # ssh there for a delegate with no connection var even under a play
        # `connection: local`), but this plugin process runs on the
        # controller and must treat its filesystem as local. A
        # controller-only plugin (fetch/wait_for_connection) instead dials
        # the delegate itself, so it needs the resolved connection.
        wire_vars["ansible_connection"] =
          if PluginManager.controller_only?(task.module_name)
            dispatch_vars["ansible_connection"]? || JSON::Any.new("local")
          else
            JSON::Any.new("local")
          end
      end

      # Remote raw must look like real's `ssh -tt` capture: ONE stream
      # carrying the command's stdout and stderr interleaved in execution
      # order, with ONLCR having turned every \n into \r\n (issue #490).
      # execute_raw_direct gets that from ssh itself; it runs the
      # command over the connection with -tt instead of staging a plugin
      # that fakes the pty (issue #2795).
      #
      # Real's controlling terminal comes from the ssh transport's -tt, so
      # a LOCAL connection has none of its own: its module process carries
      # exactly the terminal ansible-playbook itself inherited, usually
      # none when the controller runs detached (a CI job, this suite's own
      # subprocess, `| tee`). Marking a remote dispatch is what lets the
      # spawn plugins manufacture the tty only there - a synthetic one
      # under a local connection turns a /dev/tty reader that real sees EOF
      # on into a permanent hang: `sudo`'s password prompt blocks forever
      # where real answers "sudo: a terminal is required" at once (issue
      # #1728's role starts with a raw `apt -y update`).
      if goes_remote
        substituted_params = substituted_params.dup
        substituted_params["__krikri_remote_tty"] = "1"
        add_facts_ssh_session_markers(substituted_params, task, dispatch_vars)
      end

      config = build_plugin_config(task, exec_host, substituted_params, wire_vars, substituted_become_user, substituted_env, become_flag: become, become_flags: substituted_become_flags, become_method: substituted_become_method)

      # async:/poll: were already resolved before the action-plugin
      # dispatch above (see resolve_async_keyword's own comment).

      # ansible's async_wrapper gives the module no terminal of its own (a
      # remote module's only tty is the ssh connection's -tt), and this
      # engine's synthetic one costs more than parity here: it makes the
      # plugin call setsid, which moves the module out of the process group
      # the async budget kill signals, so a job that had to die at its limit
      # kept running - issue #1899's `async: 1, poll: 0` reboot idiom
      # rebooted the host under this engine while real ansible had already
      # killed the shell.
      if resolved_async && resolved_async != 0 && goes_remote && substituted_params.has_key?("__krikri_remote_tty")
        substituted_params = substituted_params.dup
        substituted_params.delete("__krikri_remote_tty")
        config = build_plugin_config(task, exec_host, substituted_params, wire_vars, substituted_become_user, substituted_env, become_flag: become, become_flags: substituted_become_flags, become_method: substituted_become_method)
      end

      # Ansible resolves a python module's interpreter from the PLAYED
      # HOST's vars even when the task itself runs on the controller
      # under a `connection: local` override (module_common's
      # _get_shebang consults task_vars regardless of the connection):
      # the ansible_python_interpreter var, or the interpreter the
      # host's own fact gathering discovered
      # (discovered_interpreter_python), is what the module payload runs
      # under, and a path that exists only on the other machine dies with
      # rc 127 and a non-JSON stdout, which real reports as the
      # module-interpreter-not-found action failure
      # (2kloc.trellis-monit's `find:` task, issue #374: the controller
      # has no /usr/bin/python3.10; the Ubuntu 22.04 target discovered
      # it at gather time). Krikri's plugins are native binaries that
      # would run happily through this exact setup, so the case is
      # detected here and shaped like real's deserialization failure.
      # The same rule covers a module run on the played host itself: real
      # executes the payload under the resolved interpreter there too, so
      # a configured path missing from the TARGET fails the task
      # (t_woerner.ipareplica's ipaclient_test, issue #1646).
      # Delegated tasks stay out of scope: the interpreter then comes
      # from the DELEGATE host's vars, which this dispatch context does
      # not carry faithfully.
      if failure = interpreter_missing_result(task, host, exec_host, vars_context, substitutor)
        return apply_changed_failed_when(task, failure, vars_context, host)
      end

      # async: 0 must run synchronously like ansible: its task executor
      # coerces async_val with int() (templated bools land as 1/0) and
      # then gates the async path on Python truthiness, where 0 is falsy -
      # e.g. async: "{{ not ansible_check_mode }}" on a real run is plain
      # synchronous execution with a registered result, not a job.
      #
      # Check mode is NOT a reason to skip the job: ansible's _execute
      # gates the async path on async_val alone and just forwards
      # check_mode onto the synthetic async_status task, so a --check run
      # still launches the job, prints "ASYNC OK on <host>: jid=<jid>"
      # and registers the wrapped result whose module half is the
      # module's own check-mode reply (live-verified vs 2.21.6 under
      # --check: started/finished/ansible_job_id/results_file around
      # "Command would have run if not in check mode", skipped: true).
      # The check-mode gate that used to sit here skipped the whole job,
      # so the registered result lost those async keys and no ASYNC OK
      # line appeared (issue #1409).
      if (async_secs = task.async_seconds) && async_secs != 0
        # async: writes this config verbatim to a job file; the detached
        # __async_run process resolves become:/become_user: back out of
        # it via the JSON::Any entry point, exactly as before. Remote
        # hosts take the SSH fire-and-forget path inside execute_async
        # (needs the substitutor/become_user context the local path
        # re-derives itself).
        async_result = execute_async(task, exec_host, config, dispatch_vars, substitutor, substituted_become_user, context_first: true)
        poll_value = task.poll_seconds || AnsibleConfig.poll_interval
        async_wrapped = !poll_value.nil? && poll_value > 0
        return apply_changed_failed_when(task, stamp_interpreter_discovery(task, host, exec_host, vars_context, async_result, async_wrapped), vars_context, host)
      end

      # raw: is an ACTION plugin in real Ansible: it hands the command
      # text to the CONNECTION (Ansible's _low_level_execute_command) and
      # returns that capture - no module to locate, transfer or run. That
      # is its entire reason to exist: `raw: apt-get install -y python3`
      # must work on a host where no module can run yet (issue #2795).
      # So it goes over the transport here, directly, never through a
      # staged plugin binary.
      if RAW_MODULES.includes?(task.action_name || task.module_name)
        result = execute_raw_direct(exec_host, dispatch_vars, substituted_params,
          become, become_user, substituted_become_flags, substituted_become_method,
          goes_remote, dispatch_timeout, task_timeout)
        if period = marker_task_timeout(result)
          return task_timeout_result(period)
        end
        return apply_changed_failed_when(task, stamp_interpreter_discovery(task, host, exec_host, vars_context, result), vars_context, host)
      end

      # The arbitrary-Python-module runner: an unavailable module with a
      # role-private `library/<name>.py` source dispatches to the
      # py_module plugin with the source embedded (base64), running it
      # on the target with the target's own python3. Reached only after
      # when_passes? let it through (see its own comment), so a python
      # module behind a false when: still skips normally.
      if task.unavailable_module && (py_source = python_module_source_for(task))
        result = execute_python_module(task, File.read(py_source), substituted_params, exec_host, dispatch_vars, wire_vars, become, become_user, substituted_become_user, substituted_env, dispatch_timeout, substituted_become_flags, daemon_scope_for(host, exec_host), context_first: true, become_method: substituted_become_method)
        if period = marker_task_timeout(result)
          return task_timeout_result(period)
        end
        # ansible-core 2.21's INJECT_INVOCATION default: the module's own
        # _return_formatted (the shim, which every py_module run now
        # uses) already popped `invocation` when the flag was absent from
        # the module args; a module that set kwargs['invocation'] itself
        # still hands one back - shed it here, matching what the
        # controller-side result would carry under the setting's
        # resolution (see InvocationInjection).
        result = InvocationInjection.strip(result) unless InvocationInjection.enabled?(vars_context)
        return apply_changed_failed_when(task, stamp_interpreter_discovery(task, host, exec_host, vars_context, result), vars_context, host)
      end

      # An unported module family that imports a client library at MODULE
      # level (`k8s`/kubernetes.core.k8s, issue #1155;
      # community.libvirt.virt, issue #1742; openstack.cloud's `os_*`
      # spellings, issue #2401) runs its synthesized import gate on the
      # target instead of taking the unavailable-module skip above: on a
      # target without that library real ansible fails the task with the
      # module's own missing-library text before touching anything - a
      # failed task, never a skip. When the gate reports the libraries
      # importable, the module would go on to talk to a cluster/cloud this
      # engine cannot reach either, so the designed unavailable-module
      # skip applies from here - registration included, exactly where the
      # skip above would have done it.
      if task.unavailable_module && (gate_source = import_gate_source_for(task, vars_context))
        # The gate stands in for a module whose client library is imported at
        # MODULE level, so real fails on that import before AnsibleModule ever
        # validates the task's arguments. Its own argument_spec is empty by
        # design, so the task's params must not reach it - otherwise the
        # shim's unsupported-parameter validation would fail the task with an
        # argspec message instead of the family's missing-library text.
        result = execute_python_module(task, gate_source, {} of String => String, exec_host, dispatch_vars, wire_vars, become, become_user, substituted_become_user, substituted_env, dispatch_timeout, substituted_become_flags, daemon_scope_for(host, exec_host), context_first: true, become_method: substituted_become_method)
        if period = marker_task_timeout(result)
          return task_timeout_result(period)
        end
        result = InvocationInjection.strip(result) unless InvocationInjection.enabled?(vars_context)
        if import_gate_passed?(result)
          register_unavailable_module(task, vars_context)
          # A LOOPED caller (defer_loop_stats) must not print or book-keep
          # here: like the skip above, its "skipping:" line prints from
          # finish_looped_task in iteration order, and the nil sentinel is
          # what its per-item bookkeeping consumes.
          return nil if defer_loop_stats
          perform_skip(task, host, item_label, defer_stats: defer_loop_stats, defer_display: false, item: nil, vars_context: vars_context)
          return nil
        end
        return apply_changed_failed_when(task, stamp_interpreter_discovery(task, host, exec_host, vars_context, result), vars_context, host)
      end

      result = PluginManager.execute_plugin(
        task.module_name,
        config,
        exec_host,
        dispatch_vars,
        become,
        become_user,
        dispatch_timeout,
        substituted_become_flags,
        daemon_scope_for(host, exec_host),
        context_first: true,
        become_method: substituted_become_method
      )

      if period = marker_task_timeout(result)
        return task_timeout_result(period)
      end
      result = shape_script_result(task, result)
      result = attach_invocation(task, substituted_params, result, InvocationInjection.enabled?(vars_context))
      apply_changed_failed_when(task, stamp_interpreter_discovery(task, host, exec_host, vars_context, result), vars_context, host)
    end

    # One definition, shared with the batcher's own raw exclusion
    # (TaskBatcher::raw_task?) - raw also aliases to shell, so a second
    # hand-maintained copy here would drift silently.
    RAW_MODULES = TaskBatcher::RAW_MODULES

    # Real's raw action (ansible/plugins/action/raw.py) passes
    # `_raw_params` to ActionBase._low_level_execute_command, which builds
    # the connection's command line exactly like this: the become wrapper
    # first, then - only when the task's `executable:` is truthy - the
    # `executable -c '<whole command>'` shell wrap. The connection then
    # runs it: `ssh -tt user@host <command>` (raw sends no stdin, so the
    # ssh plugin forces a pty - issue #490) or `sh -c <command>` for a
    # local connection (no pty there). Nothing is staged: that is what
    # makes raw able to bootstrap a host that cannot run modules yet
    # (issue #2795). No `environment:` handling here, deliberately: real
    # warns that raw does not support the keyword and ignores it.
    private def execute_raw_direct(
      exec_host : Host,
      vars : Hash(String, JSON::Any),
      params : Hash(String, String),
      become : Bool,
      become_user : String?,
      become_flags : String?,
      become_method : String?,
      remote : Bool,
      timeout : Int64?,
      task_timeout : Int64?,
    ) : JSON::Any
      # A bare-string raw's command lives under `cmd` (the parser's
      # RAW_COMMAND_MODULES shape); the mapping form's real argument is
      # `_raw_params`. Anything else was already dropped by the parser or
      # refused by raw_missing_raw_params_failure above.
      command = params["_raw_params"]? || params["cmd"]? || ""
      conn = ConnectionSettings.resolve(exec_host, vars)
      become_password = Passwords.become(vars, exec_host)
      baseline_user = remote ? conn.become_baseline_user : PluginManager.local_username
      wrapper = PluginManager.become_shell_wrapper(command, become, become_user, baseline_user,
        become_password, become_flags, become_method)
      full_command = wrapper[:command]
      if (executable = params["executable"]?) && !executable.empty?
        full_command = "#{executable} -c #{Shell.quote_arg(full_command)}"
      end

      if remote
        execute_raw_remote(exec_host, conn, full_command, wrapper[:via_stdin], timeout, task_timeout)
      else
        seconds = timeout.try { |value| value < 1 ? 1_i32 : value.to_i32 }
        result = if wrapper[:via_stdin]
                   RawCommandRunner.exec_script(full_command, timeout: seconds)
                 else
                   RawCommandRunner.exec(full_command, timeout: seconds)
                 end
        return PluginManager.task_timeout_marker(task_timeout) if result[:timed_out] && task_timeout
        raw_result(result[:exit_code], result[:stdout], result[:stderr])
      end
    end

    # `ssh -tt` gives the command the pty whose two streams arrive merged
    # with ONLCR, and leaves only the mux client's close notice on ssh's
    # own stderr - both come straight from openssh here, rather than
    # being synthesized over a plugin's pipe capture. The become-password
    # wrapper has to travel on the SSH process's stdin (the password text
    # never belongs in argv), and `bash -s` has no pty to merge through,
    # so that path takes the pipe merge plus this engine's close notice.
    private def execute_raw_remote(exec_host : Host, conn : ConnectionSettings, command : String,
                                   via_stdin : Bool, timeout : Int64?, task_timeout : Int64?) : JSON::Any
      seconds = timeout.try { |value| value < 1 ? 1_i32 : value.to_i32 } || SSHManager::DEFAULT_EXEC_TIMEOUT_SECONDS
      result = begin
        if via_stdin
          script = PluginHelpers::ScriptPtyCapture.pty_merged_command(command, true)
          SSHManager.exec_script(
            conn.conn_host, conn.user, script, conn.port,
            timeout: seconds,
            identity_file: conn.identity_file,
            extra_args: conn.ssh_extra_options,
            ssh_executable: conn.ssh_executable,
            connection: conn
          )
        else
          SSHManager.exec(
            conn.conn_host, conn.user, command, conn.port,
            timeout: seconds,
            identity_file: conn.identity_file,
            extra_args: conn.ssh_extra_options,
            ssh_executable: conn.ssh_executable,
            connection: conn,
            wrap_command: false,
            caller_args: conn.use_tty? ? ["-tt"] : [] of String
          )
        end
      rescue ex : SSHControllerError
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg, "_ansible_no_module_executed" => true}.to_json)
      rescue ex : SshCommandNotExecutableError
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg, "_ansible_no_module_executed" => true}.to_json)
      end

      if timeout && (result[:exit_code] == 137 ||
         (result[:exit_code] == 255 && result[:stderr].includes?("timed out after")))
        return PluginManager.task_timeout_marker(task_timeout)
      end

      if SSHManager.connection_level_failure?(result[:exit_code], result[:stderr], result[:stdout])
        detail = result[:stderr].strip
        return PluginManager.transport_unreachable_result(detail, nil, exec_host)
      end

      if via_stdin
        merged = result[:stdout] + result[:stderr]
        closed = PluginHelpers::ScriptPtyCapture.connection_closed_stderr(exec_host.connection_host)
        return raw_result(result[:exit_code],
          PluginHelpers::ScriptPtyCapture.pty_stdout(merged), closed)
      end
      raw_result(result[:exit_code], result[:stdout], result[:stderr])
    end

    # Ansible's raw result is the connection's own capture - rc, both
    # streams and their splitlines() - with `changed` always true and a
    # non-zero rc adding failed/msg. It is an ACTION-level failure, so the
    # [ERROR] chain reads "Action failed: non-zero return code" (issue
    # #960); the registered `exception` marker is added at register:.
    # The capture is returned untouched: command's strip_empty_ends (a
    # module-side default) never applies to raw, so trailing newlines stay
    # (`raw: echo hi` registers stdout "hi\n", issue #896).
    private def raw_result(rc : Int32, stdout : String, stderr : String) : JSON::Any
      hash = {} of String => JSON::Any
      hash["changed"] = JSON::Any.new(true)
      hash["failed"] = JSON::Any.new(rc != 0)
      hash["rc"] = JSON::Any.new(rc)
      hash["stdout"] = JSON::Any.new(stdout)
      hash["stdout_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(stdout).to_json)
      hash["stderr"] = JSON::Any.new(stderr)
      hash["stderr_lines"] = JSON.parse(PluginHelpers::AnsibleSplitlines.split(stderr).to_json)
      if rc != 0
        hash["msg"] = JSON::Any.new("non-zero return code")
        hash["_ansible_action_level"] = JSON::Any.new(true)
        hash["_ansible_error_detail"] = JSON::Any.new("Action failed: non-zero return code")
      end
      JSON::Any.new(hash)
    end

    # ActionBase.run refuses async for an action that never sets
    # _supports_async, and raw is one: `raw:` + `async:` fails with this
    # exact message rather than launching a job (live-verified vs 2.21.6).
    # The keyword can still be raw text here, so resolve it exactly like
    # the async dispatch does.
    private def raw_async_error(task : Task, vars_context : Hash(String, JSON::Any), action_name : String) : String?
      seconds = task.async_seconds
      if seconds.nil? && (raw = task.async_raw)
        begin
          seconds = substitute_async_value(VarSubstitutor.new(vars: vars_context).substitute(raw))
        rescue ex
          # An unresolvable async value is left to the async dispatch,
          # which reports it; only a template failure is answered here.
          raise ex unless render_failure?(ex)
          return nil
        end
      end
      return nil unless seconds && seconds != 0
      "This action (#{action_name}) does not support async."
    end

    # real's mod_args → parse_kv run on a templated string task arg never
    # creates the free-form command key when the string is EMPTY: parse_kv's
    # raw_params list stays empty and `_raw_params` is never added (for the
    # free-form command family krikri's wire name for that key is `cmd`).
    # `command: ''` / `shell: ''` / `raw: ''` therefore carry NO command
    # source into the module - real fails its required_one_of gate ("one of
    # the following is required: _raw_params, cmd, argv"), and `argv:` beside
    # such a value runs without any mutex complaint - while a mapping-form
    # `cmd: ''` keeps its key and reaches run_command as the falsy args that
    # raise the "Argument 'args' to run_command must be list or string"
    # TypeError (live-verified vs 2.21.6). The decision must be made on the
    # SUBSTITUTED value (a templated free-form rendering to '' drops the key
    # in real at finalization, not parse time), and only for the string task
    # form: a `cmd:` the sibling `args:` mapping supplied is a real dict-form
    # key and survives (it is exactly the mapping-form case above).
    # Private: both callers are in this file (prepare_batch_step and
    # execute_task_once).
    private def drop_empty_free_form_command(task : Task, params : Hash(String, String)) : Hash(String, String)
      return params unless task.module_args_string_form?
      dropped = false
      result = params.dup
      {"cmd", "_raw_params"}.each do |key|
        next unless result[key]?.try(&.empty?)
        next if task.args_supplied_keys.includes?(key)
        result.delete(key)
        dropped = true
      end
      dropped ? result : params
    end

    # The executable-present half of raw:'s missing-`_raw_params` behavior:
    # real's raw action reads ONLY `_raw_params` and `executable` off the
    # task args and silently ignores every other parameter - `free_form:`
    # (the docs' documented option name), `cmd:` and `argv:` alike - and
    # with `executable:` set even a NO-command-source raw task still RUNS:
    # the empty command `<executable> -c ''` exits 0 and reports plain
    # changed (live-verified vs 2.19.11). krikri executes raw through the
    # shell plugin, whose spec DOES require a command and DOES reject
    # unknown params, so params falling out of real's two reads must be
    # reduced to exactly what the action plugin would forward - with an
    # empty `_raw_params` standing in for real's defaulted-to-empty one.
    # Runs BEFORE raw_missing_raw_params_failure below: this fills the
    # `_raw_params` the crash gate checks, so the gate keeps failing only
    # the executable-less cases real crashes on (issue #765) and never the
    # executable-present ones this helper converts into the empty run
    # (issue #766). Without `executable:` real fails the task
    # controller-side instead (connection.exec_command(None) crashes) -
    # that shape is the crash gate's, not this helper's.
    private def raw_missing_command_params(task : Task, params : Hash(String, String)) : Hash(String, String)
      return params unless RAW_MODULES.includes?(task.action_name || task.module_name)
      # A bare-string raw only skips this fill when its command SURVIVED
      # drop_empty_free_form_command: `raw: ''` renders to an empty command
      # real's parse_kv drops, leaving the same no-command-source shape the
      # MAPPING form has - and with `executable:` that shape still RUNS
      # (`<executable> -c ''`, issue #766), which is exactly this fill.
      return params if task.module_args_string_form? && params.has_key?("cmd")
      return params if params.has_key?("_raw_params")
      return params unless (executable = params["executable"]?) && !executable.empty?
      kept = params.select { |key, _| key == "executable" || key.starts_with?("_ansible_") || key.starts_with?("__") }
      kept["_raw_params"] = ""
      kept
    end

    # raw:'s action plugin reads ONLY `_raw_params`
    # (ansible/plugins/action/raw.py hands `self._task.args.get('_raw_params')`
    # straight to _low_level_execute_command): `free_form:`/`cmd:`/`argv:` are
    # params it never consults, and raw has no Ansible-module side to reject
    # them either (there is no raw.py module - the action plugin talks to the
    # connection directly). A raw task whose finalized args leave
    # `_raw_params` unset therefore hands None into the connection and dies
    # on Python's "'NoneType' object is not iterable" INSIDE the action - the
    # task executor's uncaught-exception wrapper words the result
    # "Task failed: <exception>" (live-verified vs 2.19.11), and failed_when:
    # never applies (the exception escapes _execute_internal before the
    # changed_when/failed_when pass runs, live-verified). krikri aliases raw:
    # onto the shell plugin, whose required_one_of accepts cmd:/argv: and
    # words the empty case "one of the following is required: _raw_params,
    # cmd, argv" - none of which real does. Check mode diverges the same way:
    # real's action plugin returns the bare skip shape BEFORE reading any
    # args, while the aliased module-side spec check fails the task.
    private def raw_missing_raw_params_failure(task : Task, params : Hash(String, String), check_mode : Bool) : JSON::Any?
      return nil unless RAW_MODULES.includes?(task.action_name || task.module_name)
      return nil if params.has_key?("_raw_params")
      # A bare-string raw (`raw: echo hi`) is real's _raw_params shape:
      # krikri stores the same command under `cmd` for the aliased shell
      # plugin, and it must keep running - only the MAPPING form (and a
      # bare string whose empty command drop_empty_free_form_command
      # removed, `raw: ''` - real's parse_kv creates no `_raw_params` for
      # it either) can leave the command source unset (see
      # Task#module_args_string_form).
      return nil if task.module_args_string_form? && params.has_key?("cmd")
      if check_mode
        return JSON.parse({"skipped" => true, "failed" => false, "changed" => false}.to_json)
      end
      result_json = JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: 'NoneType' object is not iterable",
        "_ansible_action_level" => true,
        "_ansible_error_detail" => "'NoneType' object is not iterable",
      }.to_json)
      Krikri.mark_failed_key_order(result_json, FAILED_KEY_ORDER_MSG_FIRST)
      result_json
    end

    # raw: is an ACTION plugin with no module side, and its run() answers
    # check mode with the bare skip shape before reading a single argument
    # (ansible/plugins/action/raw.py: `if self._task.check_mode: result
    # ['skipped'] = True; return result`, live-verified vs 2.21.6), so
    # `args: {creates: ...}` never reaches the command module's gate
    # logic. krikri aliases raw: onto the shell plugin, whose own check-
    # mode branch DOES honor creates:/removes: and answered the gated
    # would-run case with "changed" where real prints "skipping:"
    # (dustinrue.xenial-bootstrap's "Install python 2.7 on xenial",
    # issue #1738).
    private def raw_check_mode_skip(task : Task, check_mode : Bool) : JSON::Any?
      return nil unless check_mode
      return nil unless RAW_MODULES.includes?(task.action_name || task.module_name)
      JSON.parse({"skipped" => true, "failed" => false, "changed" => false}.to_json)
    end

    SCRIPT_MODULES = {"script", "ansible.builtin.script", "ansible.legacy.script"}

    # yum/dnf belong here alongside script: real's dnf ACTION plugin resolves
    # its backend and, when it cannot, RETURNS a failed dict
    # (`result.update({'failed': True, 'msg': ...})` in dnf.py) instead of
    # raising - so the executor's attempt loop sees an ordinary failed
    # result and retries it like any other failure (live-verified vs
    # 2.19.11). Their `_ansible_action_level`-marked results therefore must
    # NOT take the raised-exception escape from run_until_retries.
    DICT_FAILURE_ACTION_PLUGINS = {"yum", "dnf", "ansible.builtin.yum", "ansible.builtin.dnf", "ansible.legacy.yum", "ansible.legacy.dnf"}

    # script is an ACTION plugin in real: ansible-core's script.py action
    # runs the transferred file itself and returns its OWN result dict (no
    # inner module), so task_executor's maybe_raise_on_result sees that dict
    # before any module-context wrap and raises AnsibleActionCapturedError -
    # a non-zero-exit failure renders "Task failed: Action failed: <msg>",
    # not the "Module failed:" wording a module-reflected result would get
    # (live-verified vs 2.19.11). ADD-only shaping, unlike raw's reshaped
    # contract above: the visible keys and their order must stay untouched,
    # and every visible surface (the fatal dump's clean_for_display strip,
    # register_result's `_ansible_*` reject) already hides `_ansible_*`
    # recursively, so only the failure renderer's collapse lookup reads
    # them. Gated on an `rc` key: only a result the script's own execution
    # produced carries one - the argspec-class plugin failures (mutual
    # exclusion / required_one_of) come from real's validate_argument_spec
    # raise, whose chain krikri renders WITHOUT the "Action failed."
    # segment (that rendering already matches real, and must not change).
    private def shape_script_result(task : Task, result : JSON::Any) : JSON::Any
      return result unless SCRIPT_MODULES.includes?(task.action_name || task.module_name)
      hash = result.as_h? || return result
      return result unless hash["failed"]?.try(&.as_bool?) && hash.has_key?("rc")
      msg = hash["msg"]?.try(&.as_s?)
      return result unless msg && !msg.empty?
      shaped = hash.dup
      shaped["_ansible_action_level"] = JSON::Any.new(true)
      shaped["_ansible_error_detail"] = JSON::Any.new("Action failed: #{msg}")
      JSON::Any.new(shaped)
    end

    # Modules whose registered per-item results (loop `results[]`) carry
    # Ansible's `invocation.module_args` and whose args this engine can
    # reproduce from the argspec table (verified against ansible-core 2.19.11).
    private INVOCATION_MODULES = %w[command shell stat file ping slurp lineinfile replace blockinfile find getent get_url]
    # Collection modules with the same verified shape, by FQCN (after alias resolution).
    # x509_certificate_info: path, the two defaults, then content/valid_at null (#367,
    # pacifica.ansible_certinfra's loop over its CA chain).
    private INVOCATION_FQCNS = %w[community.crypto.x509_certificate_info]

    private def attach_invocation(task : Task, params : Hash(String, String), result : JSON::Any, inject_invocation : Bool = true) : JSON::Any
      short = task.module_name.sub(/\Aansible\.(builtin|legacy)\./, "")
      fqcn = PlaybookParser::MODULE_ALIASES[task.module_name]? || task.module_name
      spec_name = if INVOCATION_MODULES.includes?(short)
                    "ansible.builtin.#{short}"
                  else
                    # a bare name resolves through the collection search path
                    INVOCATION_FQCNS.find { |name| name == fqcn || name.ends_with?(".#{fqcn}") }
                  end
      hash = result.as_h? || return result
      # A native plugin that mutates its params the way the real module
      # does (community.crypto's in-place valid_at datetime resolution)
      # hands the echoed module_args its resolved values through this
      # private marker - stripped here, before the echo is built, so it
      # never reaches the registered var (register strips _ansible_*
      # anyway) or a -v dump.
      echo_override = hash["_ansible_invocation_module_args"]?.try(&.as_h?)
      if echo_override || hash.has_key?("_ansible_invocation_module_args")
        hash = hash.dup
        hash.delete("_ansible_invocation_module_args")
        result = JSON::Any.new(hash)
      end
      # ansible-core 2.21's INJECT_INVOCATION default is false: module
      # results carry no `invocation` key at all unless the setting is
      # enabled (InvocationInjection's own comment). The gate sits after
      # the echo-marker cleanup and ahead of the echo build, so the OFF
      # case also sheds the invocation a native plugin attached itself
      # (copy's content echo, getent) or a real Python module returned in
      # its own kwargs - the same pop AnsibleModule._return_formatted
      # applies.
      unless inject_invocation
        return InvocationInjection.strip(result)
      end
      return result unless spec_name
      return result if hash.has_key?("invocation")
      # Real's module-crash output (an exception escaping the module -
      # AnsibleModule's top-level handler emits {"failed", "exception"}
      # and nothing else) carries NO invocation at all; a fail_json
      # failure - even one raised inside an active exception - keeps the
      # full shape with invocation (live-verified vs 2.19.11: x509_
      # certificate_info's invalid valid_at spec vs slurp's missing
      # source). krikri spells the crash shape with the controller's
      # "Task failed: Module failed: " msg prefix.
      return result if ModuleCrashWording.crash_msg?(hash["msg"]?.try(&.as_s?) || "")
      commandish = short == "command" || short == "shell"
      spec_params = params
      # A free-form command/shell hands its argument to the module as
      # `_raw_params`: the action plugin folds `cmd:` into it before the module
      # ever runs, so `_raw_params` is the SUPPLIED option and `cmd` an
      # unsupplied null. Folding the PARAM (rather than the already-built args)
      # is what puts both in real's slots - supplied args sort alphabetically,
      # so `_raw_params` leads and `cmd` drops back to its declaration-order
      # place among the nulls (zzet.rbenv's loop-registered shell item, #673).
      if commandish && free_form_raw_command?(task) && (raw = params["cmd"]?) && !params.has_key?("_raw_params")
        folded = params.reject { |key, _| key == "cmd" }
        folded["_raw_params"] = raw
        spec_params = folded
      end
      args = ArgspecValidator.invocation_args(spec_name, spec_params) || return result
      if echo_override
        echo_override.each { |key, value| args[key] = value }
      end
      args["_uses_shell"] = JSON::Any.new(true) if short == "shell"
      copy = hash.dup
      invocation = JSON::Any.new({"module_args" => JSON::Any.new(args)} of String => JSON::Any)
      # Real appends `invocation` at the end of the MODULE's own dict, before
      # whatever the action plugin or the controller adds afterwards. For
      # command/shell the module dict ends with `msg` (fail_json's `failed` too
      # on a non-zero rc) and the derived stdout_lines/stderr_lines come after
      # it, so the insertion point is ahead of those - live-verified 2.19.11 on
      # the success, non-zero-rc, creates-skipped and check-skipped item shapes
      # (#673), with `failed` only as the last resort for the commandish shapes
      # that carry neither derived key. For the other modules the only trailing
      # controller key is `failed: false`, which real keeps AFTER the invocation
      # (round 5410000, pacifica.ansible_certinfra's nested stat-result loop;
      # probed single-stat registers carry NO invocation at all, which the
      # non-loop path preserves elsewhere).
      anchor = if commandish
                 {"stdout_lines", "stderr_lines", "failed"}.find { |key| copy.has_key?(key) }
               else
                 copy.has_key?("failed") ? "failed" : nil
               end
      # A fail_json result is {failed, msg} from the module itself with
      # invocation appended right after (live-verified 2.19.11, x509_
      # certificate_info's non-string valid_at, #703): the "failed" anchor
      # above only fits the controller-added `failed: false` of a success.
      if !commandish && copy["failed"]?.try(&.as_bool?) == true && copy.has_key?("msg")
        new_hash = Hash(String, JSON::Any).new
        copy.each do |k, v|
          new_hash[k] = v
          new_hash["invocation"] = invocation if k == "msg"
        end
        return JSON::Any.new(new_hash)
      end
      if anchor
        new_hash = Hash(String, JSON::Any).new
        copy.each do |k, v|
          new_hash["invocation"] = invocation if k == anchor
          new_hash[k] = v
        end
        copy = new_hash
      else
        copy["invocation"] = invocation
      end
      JSON::Any.new(copy)
    end

    # The batch transports' shared entry to attach_invocation: the step
    # carries its fully-substituted params, and a step whose params are
    # unknown (older construction sites, a plugin the argspec table can't
    # reproduce) keeps its result untouched - the same no-args no-attach
    # rule attach_invocation itself applies.
    private def attach_batch_step_invocation(task : Task, step : BatchScript::Step, result : JSON::Any, inject_invocation : Bool) : JSON::Any
      return result unless (params = step.params)
      attach_invocation(task, params, result, inject_invocation)
    end

    # A whole-single-span `{{ expr }}` module/action arg whose structured
    # value is a BIGINT_SENTINEL_PREFIX-marked wide int re-marks the
    # substituted text with the sentinel, so PythonModuleRunner#typed_value
    # keeps it intact and the payload serialization (unquote_bigint_json)
    # hands the module/plugin a real Python int the way Ansible passes its
    # own (issue #695). The substituted wire text is bare digits -
    # indistinguishable from a LITERAL wide-digit string param, which
    # ansible-core keeps a str - so provenance comes from re-evaluating
    # the span STRUCTURALLY, the same seam substitute_task_params' None
    # and "[]" checks use: only a span whose structured value is a marked
    # string whose digits equal the rendered text re-marks. Side-effecting
    # spans (a lookup-carrying variable value) never re-evaluate - they
    # keep the plain digits text.
    # Structured evaluation of a whole-span template, or nil on any
    # failure (the caller then keeps the substituted text).
    private def bigint_structured_eval(raw : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      VariableSubstitutor::ExpressionEvaluator.new(vars)
        .evaluate_structured(VarSubstitutor.whole_span_expression(raw))
    rescue ex
      raise ex unless structured_evaluate_failure?(ex)
      nil
    end

    private def bigint_typed_param_text(task : Task, key : String, substituted : String,
                                        vars : Hash(String, JSON::Any)) : String
      stripped = substituted.strip
      raw = task.params[key]?
      # A quoted literal ("5", "true", "null") stays a str in ansible-core,
      # but typed_value re-infers int/bool/None from the bare text. A value
      # with no template syntax and unchanged by substitution has no
      # rendered-variable provenance, so ship it as a native JSON string.
      if raw && raw == substituted && !raw.includes?("{{") && !raw.includes?("{%") &&
         !raw.starts_with?(Krikri::NON_STRING_PARAM_PREFIX) &&
         (stripped.in?("true", "True", "false", "False", "None", "null") || stripped.to_i64?)
        return Krikri::NON_STRING_PARAM_PREFIX + substituted.to_json
      end
      # A templated arg only keeps a non-str type when the template is a
      # single `{{ expr }}` span whose value is itself an int/bool/None;
      # a str-valued variable ("5") or a multi-span/mixed template renders
      # to a str in ansible-core.
      if raw && (raw.includes?("{{") || raw.includes?("{%")) &&
         !raw.starts_with?(Krikri::NON_STRING_PARAM_PREFIX) &&
         (stripped.in?("true", "True", "false", "False", "None", "null") || stripped.to_i64?)
        if !VarSubstitutor.single_top_level_span?(raw.strip)
          return Krikri::NON_STRING_PARAM_PREFIX + substituted.to_json
        elsif !Krikri.probe_has_side_effecting_call?(raw, vars)
          rendered = bigint_structured_eval(raw, vars)
          if rendered && rendered.raw.is_a?(String)
            return Krikri::NON_STRING_PARAM_PREFIX + substituted.to_json
          end
        end
      end
      return substituted unless stripped.matches?(/\A-?(0|[1-9]\d*)\z/) && stripped.to_i64?.nil?
      return substituted unless raw && VarSubstitutor.single_top_level_span?(raw.strip)
      return substituted if Krikri.probe_has_side_effecting_call?(raw, vars)
      structured = bigint_structured_eval(raw, vars)
      return substituted unless structured && (digits = Krikri.bigint_digits(structured)) &&
                                digits == stripped
      structured.as_s
    end

    # Dispatches an unavailable-module task through the py_module plugin,
    # given the module's SOURCE TEXT - a role-private `library/<name>.py`
    # file's contents (the caller reads it, so the synthesized k8s import
    # gate dispatches through the exact same path with no temp file). The
    # source travels embedded in the plugin config (base64) so the
    # normal upload-and-execute transport works unchanged for remote
    # hosts; the module's argument dict mirrors Ansible's typed
    # JSON args for new-style modules (the params the parser already
    # JSON-encoded come back as real arrays/dicts for the module).
    private def execute_python_module(task : Task, source_text : String, substituted_params : Hash(String, String), exec_host : Host, vars_context : Hash(String, JSON::Any), wire_vars : Hash(String, JSON::Any), become : Bool, become_user : String?, substituted_become_user : String?, substituted_env : Hash(String, String)? = nil, task_timeout : Int64? = nil, become_flags : String? = nil, daemon_scope : String? = nil, context_first : Bool = false, become_method : String? = nil) : JSON::Any
      module_name = PythonModuleRunner.short_name(task.unavailable_module || task.module_name)
      # Ansible's modularizer rewrites the legacy boilerplate marker
      # into the import that pulls AnsibleModule in BEFORE style
      # detection, so the marker-bearing module ships as new-style
      # (JSON stdin args, bundled/shimmed basic.py) like any other -
      # without this the raw source ran with AnsibleModule undefined
      # (kunik.deploy-metadata's deployment_facts, issue #543).
      source_text = PythonModuleRunner.modularize(source_text)
      new_style = PythonModuleRunner.new_style?(source_text)

      # See PythonModuleRunner.missing_interpreter_line? -
      # Ansible's own "module (name) is missing interpreter line"
      # guard, which a shebangless old-style module fixture failed on
      # the real side while this engine ran it and succeeded.
      # Ansible resolves a role's action_plugins/<name>.py BEFORE the
      # library/<name> file, which roles ship only as a placeholder
      # (gzm55.local_ssh_known_hosts): the CONTROLLER-side plugin runs
      # with self._play_context carrying the connection's resolved
      # remote_addr/port, and its returned dict IS the task result -
      # register: sees the play context fields the plugin echoes and
      # the plugin's own changed/failed verdicts (issue #519; the
      # search-path rationale lives with action_plugin_source_for).
      action_plugin = action_plugin_source_for(task)
      if action_plugin
        # The typed-arg convention PythonModuleRunner.build_module_args
        # already established: a parser-marked non-string literal decodes
        # to its native JSON value, a whole-value container template back
        # into a real container, everything else stays a string.
        args = Hash(String, JSON::Any).new
        substituted_params.each do |key, value|
          next if key.in?("check_mode", "diff_mode", "_verbosity", "_environment")
          # The typed-arg convention PythonModuleRunner.build_module_args
          # already established: a parser-marked non-string literal decodes
          # to its native JSON value, a comma-joined list with marked
          # members back into a real array (issue #696 - a list arg with a
          # templated element otherwise ships the sentinel text to the
          # module), a whole-value container template back into a real
          # container, everything else stays a string.
          typed_text = bigint_typed_param_text(task, key, value, vars_context)
          args[key] = if value == Krikri::NONE_SENTINEL
                        JSON::Any.new(nil)
                      elsif quoted = Krikri.quoted_string_scalar(typed_text)
                        JSON::Any.new(quoted)
                      elsif members = Krikri.list_param_members(typed_text)
                        JSON::Any.new(members)
                      else
                        Krikri.non_string_scalar(value) || Krikri.non_string_scalar(typed_text) ||
                          PythonModuleRunner.typed_member_list(typed_text) ||
                          PythonModuleRunner.typed_value(typed_text)
                      end
        end
        # The effective connection the executor already resolved into the
        # magic var (inventory value, or this task's own connection:
        # override) - the same local-vs-ssh verdict every dispatch site
        # applies; play_context.remote_user mirrors ansible_user the same
        # way build_vars_context fills it.
        connection = vars_context["ansible_connection"]?.try(&.as_s?) ||
                     ConnectionTypes.ssm_name(exec_host, vars_context) ||
                     (PluginManager.local_connection?(exec_host, vars_context) ? "local" : "ssh")
        remote_user = vars_context["ansible_user"]?.try(&.as_s?) || exec_host.user
        # play_context.port is var-driven only: the ansible_port var when
        # one is in scope, otherwise None - even over ssh (ansible's ssh
        # connection leaves the option unset and ssh resolves the port
        # itself; live-verified both directions vs ansible-playbook
        # 2.19.11). NOT the executor's own Host#port: the implicit
        # localhost defaults that to 22 for transport dispatch, which
        # would leak a port ansible's play_context never carries.
        port = vars_context["ansible_port"]?.try(&.as_i?) ||
               vars_context["ansible_ssh_port"]?.try(&.as_i?)
        # A plugin's self._execute_module('uri', ...) must run the named
        # module on THIS task's target through the engine's own dispatch -
        # the host, connection, become and check-mode the task already
        # resolved - and hand the module's result dict back to the plugin,
        # because for these roles the inner module's result IS the task
        # result (agaffney.synology_dsm's Login fails with the uri module's
        # own message, live-verified vs 2.19.11, issue #399).
        dispatcher = ->(inner_module : String, inner_args : Hash(String, JSON::Any)) : JSON::Any {
          inner_params = Hash(String, String).new
          inner_args.each do |key, value|
            # A bigint-marked string arg the plugin passes through to a
            # native inner module demotes to its bare digits - the text
            # every native plugin's param wire has always carried for a
            # wide int (the marked form is the action-args convention
            # only, unquoted at PythonActionRunner's own payload
            # serialization).
            inner_text = value.as_s?
            inner_params[key] = inner_text && (digits = Krikri.bigint_digits(inner_text)) ? digits : (inner_text || value.to_json)
          end
          inner_task = Task.new(task.name, inner_module)
          inner_config = build_plugin_config(inner_task, exec_host, inner_params, wire_vars,
            substituted_become_user, substituted_env, become_flag: become, become_method: become_method)
          PluginManager.execute_plugin(inner_module, inner_config, exec_host, vars_context,
            become, become_user, task_timeout, become_flags, daemon_scope, context_first: true, become_method: become_method)
        }
        begin
          result = PythonActionRunner.run_action(action_plugin, module_name, args, connection,
            exec_host.connection_host, port, remote_user, become, become_user,
            resolve_task_check_mode(task, wire_vars), vars_context, dispatcher)
          # Ansible's task executor backfills `failed` (and `changed`) onto
          # every action-plugin result before it is registered, APPENDED
          # after the plugin's own keys - a dispatched plugin's dict carries
          # neither unless it sets them (live-verified vs 2.19.11:
          # `{big, v}` registers as {big, v, failed, changed}, issue #697).
          # The module path gets the same backfill from
          # PluginManager.normalize_module_result, which this branch bypasses.
          if (result_hash = result.as_h?) && !result_hash.has_key?("failed")
            result_hash["failed"] = JSON::Any.new(false)
            result_hash["changed"] = JSON::Any.new(false) unless result_hash.has_key?("changed")
          end
          # A python action plugin's returned dict bypasses
          # normalize_module_result, so project a genuine string
          # `exception` here the same way: real 2.21.6 registers the
          # literal placeholder for an action returning one verbatim,
          # and the [ERROR] chain is the bare Action failed chain, never
          # the module-failure join (live-verified vs 2.21.6, issue
          # #2671) - the text is dropped, not routed to the module-chain
          # display key.
          if (result_hash = result.as_h?) && result_hash["failed"]?.try(&.as_bool?)
            detail = result_hash["exception"]?.try(&.as_s?)
            if detail && !detail.empty? && detail != "(traceback unavailable)"
              result_hash["exception"] = JSON::Any.new("(traceback unavailable)")
            end
          end
          # Ansible's task executor classifies EVERY dict the action layer
          # returns (AnsibleActionCapturedError.maybe_raise_on_result on
          # _execute's result): a failed dict WITHOUT an exception summary is
          # an ACTION-level failure - the "Action failed." chain, not
          # "Module failed." (wcm_io_devops.conga_facts returns
          # {"failed": true, "msg": "parameter conga_environment is required"}
          # after catching its own AnsibleOptionsError, issue #658,
          # live-verified vs 2.19.11) - and a missing 'changed' key becomes
          # false, the same "set the changed property if it was missing" step
          # task_executor._execute applies to every result.
          if (shaped = result.as_h?) && shaped["failed"]?.try(&.as_bool?) == true &&
             shaped["exception"]?.nil?
            shaped["changed"] = JSON::Any.new(false) unless shaped["changed"]?
            if msg = shaped["msg"]?.try(&.as_s?)
              shaped["_ansible_error_detail"] = JSON::Any.new("Action failed: #{msg}")
            end
            shaped["_ansible_action_level"] = JSON::Any.new(true)
            result = JSON::Any.new(shaped)
          end
          return result
        rescue PythonActionRunner::ActionUnavailableError
          return JSON.parse({
            "changed" => false,
            "failed"  => true,
            "msg"     => "role-local Python action plugin (#{action_plugin}) is not supported by krikri",
          }.to_json)
        rescue ex : PythonActionRunner::ActionError
          if detail = ex.detail
            # The plugin raised AnsibleError itself: ansible's task
            # executor makes that the task's own failure - the fatal
            # msg carries the "Task failed: " prefix while the [ERROR]
            # block shows the bare text in the plain action-level chain
            # with no "Module failed." middle segment (live-verified
            # vs 2.19.11 on amtega.check_platform, issue #411).
            # An UNCAUGHT exception escaping run() lands in that same
            # task-failure shape, so it rides the same keys; when Python
            # chained the crash onto an earlier exception the block does
            # not collapse - it keeps the task's own "Task failed."
            # segment plus the crash text under "<<< caused by >>>"
            # (issue #1575).
            shaped = {
              "changed"               => JSON::Any.new(false),
              "failed"                => JSON::Any.new(true),
              "msg"                   => JSON::Any.new("Task failed: #{detail}"),
              "_ansible_error_detail" => JSON::Any.new(detail),
              "_ansible_action_level" => JSON::Any.new(true),
            } of String => JSON::Any
            shaped["_ansible_action_crash_context"] = JSON::Any.new(true) if ex.crash_context?
            return JSON.parse(shaped.to_json)
          end
          return JSON.parse({
            "changed" => false,
            "failed"  => true,
            "msg"     => ex.message.to_s,
          }.to_json)
        end
      end

      if PythonModuleRunner.missing_interpreter_line?(source_text, new_style)
        # Ansible raises this from the base action plugin's _execute_module,
        # a controller-side AnsibleError: the task fails with the "Task
        # failed: " brief and the bare message as its action-level detail,
        # not a module failure (live-verified vs ansible-core 2.21.6 with
        # a shebangless old-style library module, issue #3420). Same shape
        # as import_playbook_missing_interpreter_failure.
        detail = "module (#{module_name}) is missing interpreter line"
        return JSON.parse({
          "changed"               => false,
          "failed"                => true,
          "msg"                   => "Task failed: #{detail}",
          "_ansible_error_detail" => detail,
          "_ansible_action_level" => true,
        }.to_json)
      end

      check_mode = resolve_task_check_mode(task, wire_vars)

      py_params = substituted_params.dup
      py_params["module_name"] = module_name
      py_params["module_source"] = Base64.strict_encode(source_text)
      py_params["new_style"] = new_style.to_s
      py_params["_ansible_check_mode"] = check_mode.to_s
      if new_style
        # Each param rides through bigint_typed_param_text first: a
        # whole-span `{{ big_var }}` arg re-marks to the sentinel so
        # typed_value keeps it and the module_args JSON unquotes it into
        # a real Python int (see that helper's comment).
        typed_params = Hash(String, String).new
        substituted_params.each do |key, value|
          typed_params[key] = bigint_typed_param_text(task, key, value, vars_context)
        end
        # The task's effective diff mode (diff: keyword over --diff), the
        # same value every other dispatch hands its module as _ansible_diff.
        py_params["module_args"] = PythonModuleRunner.build_module_args(typed_params, check_mode, module_name, @verbosity, resolve_task_diff_mode(task, vars_context))
      else
        py_params["kv_argv"] = PythonModuleRunner.build_kv_argv(substituted_params).to_json
      end
      # The INJECT_INVOCATION resolution rides to the py_module plugin as
      # its own param, NOT inside module_args: the plugin adds the flag
      # to the args itself (on the shim path, which since #915 is every
      # new-style run), and the controller strips `invocation` off the
      # result when the setting is off.
      py_params["_ansible_inject_invocation"] = InvocationInjection.enabled?(vars_context).to_s

      # A role shipping its OWN custom module_utils packages (e.g.
      # linux-system-roles.storage's the Ansible module beside its
      # library/blivet.py) gets that tree bundled into the plugin config
      # the same way the module source itself travels (base64, relative
      # path -> content) - the plugin stages it under
      # the Ansible module on the target so the module's `from
      # ansible.module_utils.<role_pkg>...` import resolves, mirroring
      # Ansible's AnsiballZ bundling of the role's own
      # module_utils/. A role with NO module_utils/ directory - the
      # common case - sends no extra payload at all.
      module_utils_files = PythonModuleRunner.collect_module_utils_files(task.role_path, source_root)
      unless module_utils_files.empty?
        py_params["module_utils_files"] = module_utils_files
          .to_a.map { |rel, path| {rel, Base64.strict_encode(File.read(path))} }
          .to_h.to_json
      end

      # A module importing a COLLECTION's module_utils (the standard
      # `from ansible_collections.amazon.aws.plugins.module_utils.retries
      # import AWSRetry` of custom AnsibleAWSModule-based modules) ships
      # those files too: AnsiballZ bundles them into the payload, so real
      # runs the module on a host with no collections installed, while
      # this engine's PYTHONPATH trick only reaches the CONTROLLER's
      # install and fails over SSH (issue #1476). Resolved here, on the
      # controller, where the collections really live.
      collection_utils = PythonModuleRunner.resolve_collection_module_utils(source_text)
      if unresolved = collection_utils.missing
        # ansible's builder resolves every module_utils import on the
        # CONTROLLER before it ships anything, so a collection
        # module_utils it cannot find fails the task there, with the
        # builder's own error and no module ever running on the target.
        # This runner used to stage what it found and let the target's
        # python report the import instead, which read as a module
        # failure ("Module failed: No module named
        # 'ansible_collections'") where real reported a task-level one
        # (issue #2172).
        detail = PythonModuleRunner.module_support_code_error(
          "ansible.legacy.#{module_name}", unresolved)
        return JSON.parse({
          "changed"               => false,
          "failed"                => true,
          "msg"                   => "Task failed: #{detail}",
          "_ansible_error_detail" => detail,
          "_ansible_action_level" => true,
        }.to_json)
      end
      unless collection_utils.files.empty?
        py_params["collection_module_utils_files"] = collection_utils.files
          .to_a.map { |rel, path| {rel, Base64.strict_encode(File.read(path))} }
          .to_h.to_json
      end

      # build_plugin_config takes the effective become_user this caller
      # already carries (the var-aware resolve_task_become_user result -
      # the normal plugin path and the batch path pass the same value);
      # the dispatch below uses the fully-resolved become/become_user.

      # `become`/`become_user` here are the caller's already-resolved
      # values (resolve_task_become, with the play-level become:
      # cascade and the "root" become_user default both applied) - NOT
      # task.become?, which is only the task's OWN explicit become: key
      # and is false whenever a role relies on the PLAY's `become: true`
      # to cascade down (the common shape, since repeating become: true
      # on every task would be redundant). Using task.become? directly
      # here silently dispatched every python-module task unprivileged
      # whenever it inherited become from its play instead of setting
      # its own - found via newrelic.newrelic-infra's own library/
      # merge_yaml.py writing to a become-required system path
      # (/etc/newrelic-infra.yml) under the play's own `become: true`:
      # "Merge YAML failed due to OS error Permission denied (13)",
      # confirmed live against a real host with root/passwordless-sudo
      # already proven to work for every OTHER plugin dispatch in the
      # same play.
      config = build_plugin_config(task, exec_host, py_params, wire_vars, substituted_become_user, substituted_env, become_flag: become, become_method: become_method)

      # The DISPATCH decision gets the controller's own unflipped
      # vars_context, mirroring the normal plugin dispatch above - NOT
      # wire_vars, whose `ansible_connection=local` override exists only
      # for the plugin's own internal local-vs-remote logic once it has
      # already landed on the remote (the config JSON above carries it
      # for exactly that purpose). execute_plugin re-runs
      # remote_execution? against the vars it is handed, so handing it
      # wire_vars made every remote role-private python module execute
      # LOCALLY ON THE CONTROLLER instead of on the target: on a
      # controller without passwordless sudo the task failed outright
      # with "sudo: a password is required" (reproduced live against a
      # fresh Atlantic.net host); with one it would run the module as
      # root on the wrong machine entirely. This asymmetry (and not any
      # privilege gap inside the python subprocess) is the actual
      # newrelic.newrelic-infra merge_yaml "OS error Permission denied
      # (13)" root cause the round-79 investigation kept missing: the
      # pre-0.9.900 dispatch ran the module unprivileged on the
      # controller, whose labros account cannot write /etc/.
      PluginManager.execute_plugin(
        "ansible.builtin.py_module",
        config,
        exec_host,
        vars_context,
        become,
        become_user,
        task_timeout,
        nil,
        daemon_scope,
        context_first
      )
    end

    # A name krikri has not ported is only "unavailable" when NOTHING
    # that can run it resolves - a role-private `library/*.py` source or
    # a role-private `action_plugins/*.py` plugin. Ansible resolves a
    # bare task name against the loaded roles' (and the playbook's) own
    # action_plugins/ and RUNS that plugin: amtega.check_platform's
    # `_check_platform:` is implemented solely by
    # action_plugins/_check_platform.py with no `library/` placeholder at
    # all (issue #411 - ansible ran the plugin, which failed the task
    # with its own "<dist> distribution is not supported" AnsibleError,
    # rc=2, while this engine - finding no source - treated the name as
    # an unavailable module and exit-4s'd). So an unavailable_module with
    # an action plugin beside it is dispatched like the gzm55
    # library+action pair, not skipped; this feeds the skip and
    # registration guards in when_passes?, the run loop, the loop paths
    # and the handler paths alike.
    private def python_module_source_for(task : Task) : String?
      unavailable = task.unavailable_module || return nil
      PythonModuleRunner.find_source(
        PythonModuleRunner.short_name(unavailable),
        task.role_path,
        source_root
      ) || PythonModuleRunner.collection_source(unavailable, task.collection_scope, source_root) ||
        action_plugin_source_for(task)
    end

    # The import-gate module an unported task dispatches, or nil when no
    # gate applies (nil also means the unavailable-module skip keeps its
    # usual behavior). The families, their gate sources and whether real
    # reaches them under --check all live in ONE place,
    # PythonModuleRunner.import_gate_for; a role-private `library/<name>.py`
    # or `action_plugins/<name>.py` source still wins for every name here:
    # the gate only fires when no source for the name resolves.
    private def import_gate_source_for(task : Task, vars_context : Hash(String, JSON::Any)) : String?
      name = task.unavailable_module || return nil
      return nil unless python_module_source_for(task).nil?
      gate = PythonModuleRunner.import_gate_for(name, resolve_task_check_mode(task, vars_context)) || return nil
      gate.source
    end

    # True when a gate ran and reported that its libraries DO import: real's
    # module would then have gone on to do work this engine does not
    # implement, so the designed unavailable-module skip applies instead.
    private def import_gate_passed?(result : JSON::Any) : Bool
      result.as_h?.try(&.has_key?(PythonModuleRunner::GATE_LIBS_PRESENT)) || false
    end

    # An unported module whose Ansible implementation declares no check-mode
    # support (`AnsibleModule(supports_check_mode=False)`). Under --check
    # basic.py exits skipped before the module body does anything, so real
    # prints the same plain "skipping:" line this engine's unavailable-module
    # skip prints and keeps exit 0 - there is no work to report as
    # unportable, and the exit-4 accounting used to add a "uses unimplemented
    # plugin" line real never had (issue #1647: artem_shestakov.
    # elasticsearch_exporter's community.general.consul task on rocky, a
    # check-mode run where real exited 0). Every other unported module keeps
    # the accounting: one that DOES support check mode is RUN by real there,
    # and then the named module is what tells the role tester the divergence
    # belongs to an untracked community module (issue #1359,
    # community.general.portage). Both spellings a task can carry are listed
    # because an unresolvable name keeps exactly what the task wrote.
    UNAVAILABLE_MODULES_WITHOUT_CHECK_MODE = Set{
      "consul",
      "community.general.consul",
      # community.rabbitmq.rabbitmq_user builds its AnsibleModule with
      # supports_check_mode=False, so real's --check run exits through basic.py's
      # plain skip before the module body runs and keeps exit 0 (issue #3222:
      # galaxyproject.rabbitmq's users.yml task on rocky, where real skipped
      # both user tasks and exited 0 while krikri printed a report and exited 4).
      "rabbitmq_user",
      "community.rabbitmq.rabbitmq_user",
      # community.digitalocean.digital_ocean_domain builds its AnsibleModule
      # without supports_check_mode=True, so real's --check run exits through
      # basic.py's plain skip before the module body runs and keeps exit 0
      # (issue #3276: stancel.add_digitalocean_dns_entries' two DNS tasks,
      # where real skipped both and exited 0 while krikri reported the module
      # twice and exited 4). The bare spelling reaches the same collection
      # module through ansible-core's builtin-runtime redirect.
      "digital_ocean_domain",
      "community.digitalocean.digital_ocean_domain",
    }

    # Whole families whose unported modules real never runs under --check.
    # google.cloud generates every module from GcpModule, which passes no
    # supports_check_mode, and only the read-only `_info` readers opt in with
    # `GcpModule(..., supports_check_mode=True)` - so a mutating `gcp_*`
    # module is skipped by real before its body does anything, exactly like
    # the openstack.cloud modules PythonModuleRunner.check_mode_skipped?
    # lists. Keyed on the name the task wrote (bare short form or the FQCN):
    # listing single modules leaves the next GCP role to diverge the same way
    # (issue #1744: tansudasli.gcp_instances'
    # gcp_compute_disk/gcp_compute_address/gcp_compute_instance tasks on
    # rocky, where real's --check run skipped them all and exited 0 while
    # krikri reported all three modules and exited 4).
    private def unavailable_module_without_check_mode?(name : String) : Bool
      return true if UNAVAILABLE_MODULES_WITHOUT_CHECK_MODE.includes?(name)
      # openstack.cloud's no-check-mode modules, keyed on the name real's
      # redirect chain ENDS at: the legacy bare `os_*` spellings land there
      # (issue #2268's os_client_config, issue #2401's os_keypair). Same
      # question the import gate asks, so the two cannot disagree.
      return true if PythonModuleRunner.check_mode_skipped?(name)
      short = name.starts_with?("google.cloud.") ? name.lchop("google.cloud.") : name
      return false unless short.starts_with?("gcp_")
      # `_info` readers run a real --check query against GCP (the deprecated
      # `_facts` spelling routes to them), so their exit-4 accounting stays the
      # triage signal it is for every other module.
      !short.ends_with?("_info") && !short.ends_with?("_facts")
    end

    # The same accounting as reachable_unavailable_modules, but keeping the
    # TASK name beside the module. The end-of-run report names both, in the
    # wording playbook_parser.cr's validate() already uses for its
    # parse-time warning - "Task '<name>' uses unimplemented plugin:
    # <module>" - so whoever reads the log can tell WHICH task was dropped.
    # The role tester's COMMUNITY_MODULE_MISSING reclassification matches a
    # divergent diff block against those names (Summary.warned_tasks).
    # Keyed per {task, module}: a loop's N items over one task report once,
    # while two differently-named tasks over one module report twice - the
    # module-only set above cannot tell those apart. The name keeps exactly
    # the spelling the task wrote, like the plain set.
    getter reachable_unavailable_module_tasks = Set(Tuple(String, String)).new

    # Records an unavailable module for the end-of-run exit-4 accounting,
    # except where real answers the task with a plain check-mode skip and
    # nothing else (see unavailable_module_without_check_mode?).
    private def register_unavailable_module(task : Task, vars_context : Hash(String, JSON::Any)) : Nil
      name = task.unavailable_module || return
      return if resolve_task_check_mode(task, vars_context) && unavailable_module_without_check_mode?(name)
      reachable_unavailable_modules << name
      reachable_unavailable_module_tasks << {task.name, name}
    end

    # The runtime counterpart of collection_index.local_action_plugin?:
    # the resolving role's own action_plugins/ wins; a plugin that lives
    # only in a META DEPENDENCY role's action_plugins/ resolves through
    # the loaded-role registry (ansible's add_all_plugin_dirs puts every
    # loaded role's action_plugins/ on the search path in load order);
    # then the playbook's own action_plugins/ dir, and finally Ansible's
    # configured action dirs (search-order-last there, issue #793).
    #
    # A playbook-adjacent collection's `plugins/action/<name>.py` comes
    # last, after every loader PATH ansible's action loader searches, and is
    # looked up by collection: an FQCN names exactly one collection, a bare
    # name is walked through the task's `collections:` scope in order. That
    # is the collection playbook case of issue #2821 - real's action loader
    # finds the collection's plugin for the bare name before its module
    # loader ever runs, and the plugin's own returned dict is the result.
    private def action_plugin_source_for(task : Task) : String?
      written_name = task.unavailable_module || task.module_name
      module_name = PythonModuleRunner.short_name(written_name)
      if (rp = task.role_path) && !rp.empty?
        own = File.join(rp, "action_plugins", "#{module_name}.py")
        return own if File.file?(own)
      end
      if found_root = PythonFilterRunner.loaded_role_roots("action_plugins")
           .find { |candidate| File.file?(File.join(candidate, "#{module_name}.py")) }
        return File.join(found_root, "#{module_name}.py")
      end
      unless source_root.empty?
        pb_plugin = File.join(source_root, "action_plugins", "#{module_name}.py")
        return pb_plugin if File.file?(pb_plugin)
      end
      PythonFilterRunner.configured_roots("action", "ANSIBLE_ACTION_PLUGINS").each do |root|
        configured = File.join(root, "#{module_name}.py")
        return configured if File.file?(configured)
      end
      PythonModuleRunner.collection_action_source(written_name, task.collection_scope, source_root)
    end

    # Whether a Python ACTION plugin answers this task's name instead of the
    # ActionPluginManager class of the same leaf. Real's action loader
    # searches the role/playbook paths and the task's collection scope
    # BEFORE ansible-core's own action plugins, so a scoped collection's
    # `plugins/action/debug.py` runs for a bare `debug:` (issue #2821) where
    # that registry would dispatch DebugActionPlugin. Such a task is
    # unresolved at parse time (its unavailable_module is the as-written
    # name) with a python action source; every ActionPluginManager dispatch
    # site must leave it to the unavailable-module python path instead.
    private def python_action_plugin_task?(task : Task) : Bool
      task.unavailable_module.nil? ? false : !action_plugin_source_for(task).nil?
    end

    # async:/poll: - runs the module as a detached background OS process
    # (spawned via a hidden `__async_run` re-invocation of this same
    # binary, not a Fiber, so the job survives even if the poll loop or
    # the whole playbook run finishes first - closer to how Ansible's
    # background job outlives the control connection). Local connections
    # use that path; REMOTE connections (round 189: mrlesmithjr.
    # change-hostname's own `shutdown -r now` + `async: 1`/`poll: 0`
    # reboot idiom) previously failed outright ("async: is only supported
    # for local connections"), so the host never rebooted while
    # Ansible's fire-and-forget ran it. Remote async now mirrors
    # Ansible's ~/.ansible_async model: the plugin binary is uploaded,
    # then nohup-launched detached on the target with its stdout (the
    # module's own JSON result) collected into ~/.ansible_async/<jid>
    # via an atomic tmp+mv, and poll:ed by cat-ing that file over SSH.
    # Ansible's TaskExecutor collects every deprecation emitted while the
    # task ran into its DeferredWarningContext and puts the collected list
    # on the result as `deprecations` (executor/task_executor.py's
    # result.update(deprecations=...)) - live-verified vs 2.19.11 via
    # register on a failing community.mysql.mysql_info task. For a
    # redirected community.mysql module that is one entry per task
    # occurrence (the console [DEPRECATION WARNING] line, emitted at
    # task-load time by parse_tasks, dedups separately). A result where
    # no module ever ran keeps nothing (unreachable, connection failure,
    # uncaught crash), but a MODULE-SIDE skip does keep it: the module
    # was loaded and ran in check mode before exiting skipped=true
    # (live-verified vs 2.21.6: a check_mode community.mysql.
    # mysql_variables task registers changed, failed, skipped,
    # deprecations, msg). A when:-skipped task never reaches this
    # function at all (its register is built from the evaluated
    # condition), which is what keeps its entry out.
    private def attach_module_redirect_deprecations(task : Task, result : JSON::Any) : JSON::Any
      entry = PlaybookParser.redirect_deprecation_result_entry(
        task.module_deprecation_spelling || task.module_name, task.collection_scope) || return result
      # A task that ran the role's / playbook's own `library/` file rather
      # than the collection module the bare name redirects to carries no
      # load-time deprecation at all in real (issue #2329 - the same shadow
      # that silences the console line in parse_task, checked after the
      # table lookup so only a deprecated name pays the filesystem scan).
      return result if PlaybookParser.bare_name_with_library_source?(task.module_name, task.role_path, source_root)
      hash = result.as_h? || return result
      return result if hash.has_key?("deprecations")
      return result if hash["unreachable"]?.try(&.as_bool?)
      return result if hash["_connection_failure"]?.try(&.as_bool?)
      # The load-time module deprecation bypasses the crash wrapper: real
      # attaches the `deprecations` entry even when the module dies with an
      # uncaught exception (live-verified vs 2.19.11: apt_repository's
      # permission-denied fail_json and mysql_info's connect failure both
      # carry the entry), unlike the module-side `_ansible_core_deprecations`
      # removed-param deprecations the wrapper drops on a crash.
      hash["deprecations"] = JSON::Any.new([entry] of JSON::Any)
      # The console block was already emitted at task-load time by
      # parse_tasks; mark the leading entry as covered so ResultDisplay's
      # module-result deprecation walk does not print it a second time.
      covered = hash["_ansible_controller_deprecations"]?.try(&.as_i?) || 0
      hash["_ansible_controller_deprecations"] = JSON::Any.new((covered + 1).to_i64)
      JSON::Any.new(hash)
    end

    # A {{ }}-wrapped changed_when:/failed_when:'s render-phase failure:
    # carries the already-worded text (an unknown filter/test's "Syntax
    # error in template: ...", a consumed undefined's "Error while
    # evaluating conditional: ...", a raising method's "Error rendering
    # template:/expression: ..." - all applied by
    # substitute_conditional_rendering_errors) so the shared conditional
    # rescue can store it verbatim instead of re-wrapping it with the
    # unbraced form's own wording.
    class ChangedFailedWhenRenderSyntaxError < Exception
      getter cause_text : String?

      def initialize(message : String, @cause_text : String? = nil)
        super(message)
      end
    end

    # The {{ }}-wrapped form of a changed_when:/failed_when: compiles its
    # filter names during the RENDER (VarSubstitutor#substitute), before
    # the unbraced expression form's own compile gate inside
    # ConditionalEvaluator ever runs - and real words the two failure
    # classes differently (issue #871, Wtower.python-latest's
    # `failed_when: "{{ ... | version_compare(...) }}"` stores
    # "Syntax error in template: No filter named 'version_compare'."
    # in failed_when_result, live-verified vs 2.19, where the unbraced
    # form's compile keeps the "Syntax error in expression:" wording).
    # The same split the when: paths already make (when_passes?'s
    # braced-render rescue) - tagging the render-phase raise lets the
    # shared rescue word each phase like real does.
    private def substitute_conditional_rendering_errors(substitutor : VarSubstitutor, clause : String) : String
      # ALLOW_EMBEDDED_TEMPLATES off: no embedded constant renders, so the
      # clause reaches the expression evaluator exactly as written
      # (issue #2948).
      return clause unless ConditionalEvaluator.render_embedded_constants?(clause)
      begin
        # strict: real ansible renders the clause's embedded `{{ }}` spans
        # with its ordinary strict templar before evaluating the expression
        # as one, so a span that CONSUMES a missing attribute/key fails the
        # clause (live-verified vs 2.21.6, issue #1987: freedomofpress.
        # riemann's `failed_when: x.stdout != "{{ y.stat.md5 }}  z"` on a
        # stat result that no longer carries md5). This used to render
        # leniently, which turned the miss into an empty string, so the
        # comparison just produced a verdict - here a spurious True.
        # Tolerating shapes (`default(...)`, `is defined`) still pass the
        # strict span's own probe and keep rendering as before.
        substitutor.substitute(clause, strict: true)
      rescue e : UndefinedVariableError | RenderExpressionError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | Krikri::ExpressionFailure
        # Render-phase failures word themselves once at the shared wording
        # table (a whole-template clause gets "Error rendering template:" /
        # "Syntax error in template:"; a bare undefined name keeps the
        # conditional-evaluation wording), so changed_when:/failed_when: and
        # when: cannot drift apart on a new failure class.
        raise ChangedFailedWhenRenderSyntaxError.new(
          ConditionalEvaluator.conditional_failure_detail(e, clause, render_phase: true),
          plugin_failure_cause(e))
      rescue e : Krikri::FilterPluginTemplateError
        detail = PluginFailure.executed_filter_detail(e.raw_message) || e.raw_message.sub(/\Aline \d+: /, "")
        raise ChangedFailedWhenRenderSyntaxError.new(detail, plugin_failure_cause(e))
      end
    end

    # The *_when_result text for a changed_when:/failed_when: evaluation
    # that RAISED. ansible-core 2.19's strict conditional-type error
    # ("Conditional result (...) was derived from value of type 'int'.
    # Conditionals must have a boolean result.") is raised at the CHECK
    # step, outside task_executor.py's `except AnsibleError` conditional-
    # evaluation trap: its stored text carries NO "Error while evaluating
    # conditional: " prefix (issue #262 - jgkim.atom's
    # `failed_when: return_value.rc` stored the prefixed shape, real the
    # bare lineage-decorated one) and gets the same decoration when:
    # already owns. Every other raise shape keeps the prefixed trap
    # wording - including the other ConditionalBooleanError variants
    # (e.g. the Omit scalar), which the issue's observed check-step
    # wording never covers.
    private def changed_failed_when_error_text(task : Task, key : String, raw : String?, host : Host, exc : Exception) : String
      message = exc.message || ""
      # A braced form's render-phase failure arrives pre-worded by
      # substitute_conditional_rendering_errors - stored verbatim.
      return message if exc.is_a?(ChangedFailedWhenRenderSyntaxError)
      # The strict conditional-type wording is the one raise ansible stores
      # bare; the other ConditionalBooleanError shapes (e.g. the Omit
      # scalar) keep the conditional-evaluation trap prefix.
      if exc.is_a?(ConditionalEvaluator::ConditionalBooleanError) && !message.starts_with?("Conditional result (")
        return "#{ConditionalEvaluator::CONDITIONAL_EVALUATION_PREFIX}#{message}"
      end
      detail = ConditionalEvaluator.conditional_failure_detail(exc, raw || "")
      return detail unless exc.is_a?(ConditionalEvaluator::ConditionalBooleanError)
      # A reference to the task's OWN register is the one runtime value
      # the lineage lookup can't classify here: the register is merged
      # into this clause's evaluation context but is not applied into
      # the origin-tracked layers until after the result finalizes, so
      # the bare-reference branch of decorate_conditional_value_origin
      # would find no origin and leave the message undecorated. Real
      # treats registered-result lineage as runtime and labels the
      # clause's own value token (bare self-register dict shape
      # live-verified vs 2.19.11). Compound forms reach the same clause
      # token through the decorate path's compound branch by
      # construction, so only the bare identifier needs pinning here.
      if (reg = task.register) && !reg.empty? && raw.try(&.strip) == reg
        return detail unless (tok = when_token_position(task, key, raw))
        return with_origin_clause(detail, "'#{tok[0]}:#{tok[1]}:#{tok[2]}'")
      end
      decorate_conditional_value_origin(task, detail, host, operand: raw, clause_key: key, clause_raw: raw)
    end

    # Tasks real answers with an ACTION result rather than one parsed out of
    # a module's JSON: raw: and script: hand their payload straight to the
    # connection (no module side at all), and the controller-only action
    # plugins (debug/assert/fail/set_fact/pause/add_host/synchronize) build
    # their dict in the action. UnifiedTaskResult's is_module flag - the
    # thing that picks the "Module failed." segment - is only ever set for
    # `from_module_result_dict`, so these keep "Action failed." even over an
    # already-failed result (live-verified vs 2.21.6: `raw: /bin/false` and
    # `script: /bin/false` both read "Task failed: Action failed: A
    # 'changed_when' expression failed: ...", where a `/bin/false` command
    # task reads "Module failed: ..." - jasonheecs.digitalocean's own "Install
    # Python 2.x" raw task, issue #2248).
    NO_MODULE_RESULT_MODULES = Set{
      "raw", "ansible.builtin.raw", "ansible.legacy.raw",
      "script", "ansible.builtin.script", "ansible.legacy.script",
      Task::INCLUDE_VARS_MODULE,
    }

    # The middle segment a raising clause's chain carries: "Module" only for
    # an already-failed result a MODULE produced, "Action" everywhere else -
    # including an already-failed raw:/script:/action-plugin result, whose
    # result dict real never normalized with the module error class.
    private def conditional_failure_segment(task : Task, module_failed : Bool) : String
      return "Action" unless module_failed
      name = task.action_name || task.module_name
      return "Action" if NO_MODULE_RESULT_MODULES.includes?(name)
      return "Action" if ActionPluginManager.skips_module_dispatch?(name)
      "Module"
    end

    # ansible-core 2.21 labels a RAISING changed_when:/failed_when: with the
    # clause that raised, and renders its own three-part [ERROR] block
    # (live-captured vs 2.21.6):
    #
    #   [ERROR]: Task failed: Action failed: A 'changed_when' expression
    #            failed: <detail>
    #   Task failed: Action failed.
    #   Origin: <task name line>
    #   <<< caused by >>>
    #   A 'changed_when' expression failed: <detail>
    #   Origin: <clause value token>
    #
    # A MODULE result that had ALREADY failed keeps its own registered msg
    # and shows "Module failed" in the block instead (an already-failed
    # ACTION result keeps "Action failed" - see
    # #conditional_failure_segment), and real moves that result's traceback
    # placeholder into `<clause>_when_suppressed_exception` (live-verified:
    # a /bin/false command task with a raising failed_when registers the
    # module's own msg plus
    # failed_when_suppressed_exception: "(traceback unavailable)").
    private def record_conditional_clause_failure(hash : Hash(String, JSON::Any), task : Task, clause_key : String, raw : String?, host : Host, module_failed : Bool, detail : String, defer_block : Bool = false, cause_text : String? = nil) : Nil
      # A loop item's block belongs right before its own result line, after
      # the earlier items' lines, so it waits for the display path too. A
      # retried item keeps the inline emission.
      defer_block ||= task_has_loop?(task) && task.until_condition.nil?
      segment = conditional_failure_segment(task, module_failed)
      if module_failed
        hash["#{clause_key}_suppressed_exception"] = hash.delete("exception") || JSON::Any.new("(traceback unavailable)")
      else
        # A module that returned its OWN non-empty msg keeps it (real only
        # replaces an absent/empty one - live-verified vs 2.21.6:
        # `debug: msg=hello` behind a raising changed_when keeps "hello"
        # while a command result, whose msg is empty on success, gets the
        # clause chain).
        existing = hash["msg"]?.try(&.as_s?)
        if existing.nil? || existing.empty?
          hash["msg"] = JSON::Any.new(conditional_clause_failure_text(clause_key, segment, detail))
        end
      end
      if defer_block
        # A batch group's members are all prepared - and their real results
        # all applied - before ANY of them displays, and a member an earlier
        # failure halts the play before is never reached at all. Ride the
        # same deferred-block marker an arg-finalization failure uses so the
        # display path prints this chain under this member's own banner, and
        # only if the play actually reaches it (issue #1764).
        if text = conditional_clause_error_block_text(task, clause_key, raw, segment, detail, cause_text)
          hash["_ansible_finalization_error_block"] = JSON::Any.new(text)
        end
      else
        emit_conditional_clause_error_block(task, clause_key, raw, segment, detail, cause_text)
      end
      # The block above is the whole display for this failure - keep
      # ResultDisplay's generic "Action failed."/"Module failed." chain
      # from printing a second, unlabelled one.
      hash["_ansible_conditional_clause_emitted"] = JSON::Any.new(true)
    end

    # Runs *block* with the clause's own value position registered as the
    # fiber's current templated-param site, so a deprecation raised while
    # the clause resolves names (the top-level fact alias read) carries
    # the clause value's Origin the way ansible-core's points at it
    # (live-verified 2.21.6: `changed_when: ansible_os_family == 'x'`
    # reports the value token's column).
    private def with_conditional_param_site(task : Task, key : String, raw : String, & : -> T) : T forall T
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, key, raw)
      begin
        yield
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # Evaluates one changed_when:/failed_when: clause and records the
    # shared Ansible-shaped failure when it raises. The untrusted guard,
    # param-site registration, delimiter deprecation, braced-span render
    # and strict evaluate are identical for both clauses; only failed_when:
    # has extra post-processing of its verdict (the suppressed-exception
    # synthesis and the True-verdict replacement), so that stays in the
    # caller and runs only when this returns a verdict. Returns the
    # verdict, or nil after recording a raise exactly as the previous
    # per-clause rescue ladders did (failed: true, the clause's
    # `*_when_result` detail, and the [ERROR] chain via
    # record_conditional_clause_failure).
    private def evaluate_changed_failed_when_clause(
      task : Task,
      clause_key : String,
      clause : String,
      substitutor : VarSubstitutor,
      eval_context : Hash(String, JSON::Any),
      host : Host,
      hash : Hash(String, JSON::Any),
      module_failed : Bool,
      defer_block : Bool,
    ) : Bool?
      if ConditionalEvaluator.empty_conditional?(clause)
        hash["failed"] = JSON::Any.new(true)
        hash["#{clause_key}_result"] = JSON::Any.new(ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE)
        record_conditional_clause_failure(hash, task, clause_key, clause, host, module_failed,
          ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE, defer_block)
        return nil
      end
      if ConditionalEvaluator.untrusted_conditional?(clause_key, clause, eval_context)
        raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
      end
      if delimiter = ConditionalEvaluator.template_delimiter_error(clause)
        raise ChangedFailedWhenRenderSyntaxError.new(delimiter)
      end
      if syntax = ConditionalEvaluator.compile_error(clause)
        raise ChangedFailedWhenRenderSyntaxError.new(syntax)
      end
      pending_delimiters_deprecation = conditional_delimiters_deprecation_text(task, clause, clause_key, eval_context)
      with_conditional_param_site(task, clause_key, clause) do
        LookupReplay.scope do |_|
          rendered_condition = substitute_conditional_rendering_errors(substitutor, clause)
          emit_conditional_delimiters_deprecation(pending_delimiters_deprecation)
          ConditionalEvaluator.raise_templated_undefined_condition(clause, rendered_condition, eval_context)
          ConditionalEvaluator.evaluate(rendered_condition, eval_context, strict: true, raise_undefined: true)
        end
      end
    rescue e : ConditionalEvaluator::ConditionalBooleanError | ConditionalEvaluator::UndefinedVariableError | ConditionalEvaluator::UntrustedExpressionError | Krikri::ExpressionFailure | Krikri::FilterPluginTemplateError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | ChangedFailedWhenRenderSyntaxError | RenderExpressionError
      hash["failed"] = JSON::Any.new(true)
      detail = if e.is_a?(Krikri::FilterPluginTemplateError)
                 PluginFailure.executed_filter_detail(e.raw_message) || e.raw_message.sub(/\Aline \d+: /, "")
               else
                 changed_failed_when_error_text(task, clause_key, clause, host, e)
               end
      hash["#{clause_key}_result"] = JSON::Any.new(detail)
      cause = e.is_a?(ChangedFailedWhenRenderSyntaxError) ? e.cause_text : plugin_failure_cause(e)
      record_conditional_clause_failure(hash, task, clause_key, clause, host, module_failed, detail, defer_block, cause)
      nil
    end

    private def apply_changed_failed_when(task : Task, result : JSON::Any, vars_context : Hash(String, JSON::Any), host : Host, defer_block : Bool = false) : JSON::Any
      # assert:'s non-bool that: failure rides its raw item text for the
      # fatal msg's lineage clause - inert for every other result shape.
      result = decorate_assert_that_origin(task, result, host)
      # An undefined-name that: failure's chain pins its bare missing-name
      # record at the failing value's defining site; only the executor has
      # the var layers to resolve it (see attach_assert_that_cause_origin).
      result = attach_assert_that_cause_origin(task, result)
      # A templated action's resolved module name only exists on the
      # shallow copy resolve_templated_action made inside execute_task_once,
      # but the display runs later against the shared original task (whose
      # module_name is still the raw `{{ }}` text). Stash it as a private
      # key so the display path can prefer it - the same `_ansible_*`
      # keys register strips, so a registered var never carries it.
      if (resolved = task.resolved_templated_name) && (hash = result.as_h?) && !hash.has_key?("_ansible_templated_module_name")
        hash["_ansible_templated_module_name"] = JSON::Any.new(resolved)
        result = JSON.parse(hash.to_json)
      end
      result = attach_module_redirect_deprecations(task, result)
      # Every module run's result passes here, including a loop's items and
      # an until:/retries: attempt - see
      # attach_role_module_utils_shadow_deprecations (issue #2217).
      result = attach_role_module_utils_shadow_deprecations(task, result)
      changed_when = task.changed_when
      failed_when = task.failed_when
      return refill_unknown_error_msg(task, result) unless changed_when || failed_when

      # A `_connection_failure` result (PluginManager's own marker for
      # "no module ever ran to produce a real result" - a become
      # failure, a crashed/missing plugin binary, an SSH-level nonzero
      # exit) has no module JSON for failed_when:/changed_when: to
      # reinterpret in the first place. Ansible's own equivalent
      # (a become/connection failure - e.g. "Premature end of stream
      # waiting for become success") is unignorable by failed_when: -
      # verified live against ansible-core 2.19.4: a `delegate_to:
      # localhost` task needing a sudo password it doesn't have aborts
      # the whole play as `fatal:`, even with `failed_when: false` set,
      # while this engine previously let failed_when: false suppress it
      # and continue. Found via buluma.checkmk_agent's own "Download
      # check_mk_agent installer (deb)" task (`delegate_to: localhost,
      # failed_when: false`, inheriting the play's `become: true`).
      return refill_unknown_error_msg(task, result) if result.as_h?.try(&.["_connection_failure"]?.try(&.as_bool?))

      # A result that mirrors a RAISED controller-side exception (a bare
      # AnsibleActionFail or an uncaught action-plugin crash - see
      # Krikri::RAISED_ACTION_EXCEPTION_KEY) never reaches ansible's
      # changed_when:/failed_when: evaluation: the exception escapes
      # _execute_internal before that block, so the fatal result carries
      # neither verdict and `failed_when: false` cannot rescue it. Found via
      # boredomwontgetus.cmkclient's `copy:` on a controller-side src the
      # playbook did not ship: real's register holds only
      # changed/failed/exception/msg, this engine added changed_when_result
      # (issue #2935).
      return refill_unknown_error_msg(task, result) if Krikri.raised_action_exception?(result)

      # A GENUINELY-skipped result (a module returning `skipped: true` -
      # check-mode skip markers, module-side conditional skips) never
      # gets changed_when:/failed_when: evaluated - ansible-core 2.19.4's
      # own guard is `if 'skipped' not in result:` (executor/task_
      # executor.py, the comment reads "if we didn't skip this task, use
      # the helpers to evaluate the changed/failed_when properties").
      # Note this does NOT cover the command/shell `creates:`/`removes:`
      # skip: that result carries no `skipped` key there (it's an
      # ordinary ok result with the full module shape, rc: 0 included -
      # see the plugins' own skip branches), so its changed_when: IS
      # evaluated, exactly as in Ansible.
      return refill_unknown_error_msg(task, result) if result.as_h?.try(&.["skipped"]?.try(&.as_bool?))

      eval_context = vars_context
      if (register_name = task.register) && !register_name.empty?
        eval_context = vars_context.dup
        eval_context[register_name] = with_command_lines_augmented(result)
      end

      # set_fact:'s own result carries the facts it just set under
      # "ansible_facts" (see SetFactActionPlugin), applied into the real
      # vars_context by the caller only AFTER this returns - but
      # Ansible evaluates changed_when:/failed_when: against the task's
      # OWN result, which for set_fact already has those facts merged in.
      # Found via smlloyd.authselect (RHEL-family round 60487): `set_fact:
      # {authselect_current_profile: ...}` with a `changed_when:` that
      # references `authselect_current_profile` right back - Ansible
      # resolves it fine, this engine raised "'authselect_current_profile'
      # is undefined" without this merge.
      if (facts = result.as_h?.try(&.[]?("ansible_facts"))) && (facts_hash = facts.as_h?)
        eval_context = eval_context.dup if eval_context.same?(vars_context)
        facts_hash.each { |key, value| eval_context[key] = value }
      end

      hash = result.as_h.dup

      # changed_when/failed_when share one substitutor: VarSubstitutor is
      # stateless with respect to a given vars hash (its only mutator,
      # set_variable, is never called from here), so building it twice
      # for the identical eval_context was pure waste.
      if changed_when || failed_when
        substitutor = VarSubstitutor.new(vars: eval_context, host_name: host.name)

        # raise_undefined: true - ansible-core 2.19 raises while
        # EVALUATING a changed_when:/failed_when: that reaches an
        # undefined reference ("object of type 'dict' has no attribute
        # 'diff'" for cloudalchemy.pushgateway's own `changed_when`
        # against a result dict carrying no `diff` key) and fails the
        # task. This path used to be deliberately lenient - the miss
        # read as falsy and the task rc=0'd with "no change", which is
        # the same silent-corruption shape as an unrendered undefined
        # in a template: no error, wrong verdict, and everything
        # downstream trusting it. `when:` (Executor#when_passes?) and
        # `assert:` already own the identical flag; changed_when:/
        # failed_when: were the last lenient conditional entry point.
        # Same narrow scope as there: only a BARE or DOTTED reference
        # reaching evaluate_value's own "not found" exit raises - a
        # `| default(...)`-guarded chain stays lenient, as it must.
        # task_executor.py's `except AnsibleError` tail (shared note
        # for both clauses): a changed_when:/failed_when: evaluation
        # that RAISES sets failed=True and records the error text -
        # with Ansible's own "Error while evaluating conditional: "
        # prefix - in changed_when_result/failed_when_result, and never
        # touches the module's own msg. The one observed exception is
        # the strict conditional-type wording, stored bare and
        # lineage-decorated instead (changed_failed_when_error_text,
        # issue #262). This used to overwrite msg with
        # the evaluation error, so an argspec-violation result
        # (unsupported parameter) with a broken changed_when: reported
        # "object of type 'dict' has no attribute 'stat'" as its msg
        # where real kept "Unsupported parameters for (...) module: ..."
        # and carried the evaluation error in changed_when_result
        # (live-verified vs 2.19.11 with stat's removed get_md5, round
        # 5220000). UnknownFilterError joins the same rescue (jasonheecs.
        # digitalocean's `changed_when: not python_check.stdout |
        # search('/bin/python')` - `search` is a real-Ansible TEST, not
        # a filter, so Ansible fails the task with "No filter named
        # 'search'.") - previously only the two conditional errors were
        # caught here and the unknown-filter raise escaped all the way
        # out of #run, crashing the whole binary with a stack trace.
        # condname is the clause being evaluated when the error raised
        # ('changed' first, then 'failed').
        # On a result the module did NOT already fail, a RAISING
        # changed_when: finalizes like failed_when:'s failure does - real
        # 2.19.11 routes it through AnsibleActionCapturedError, so the
        # msgless result gets "Task failed: Action failed: Unknown error."
        # (live-verified with file state=absent + a changed_when on
        # result.diff). A result already failed by a MODULE was normalized
        # with the module's own class ("Module failed.") before
        # changed_when: ever ran, and must keep that shape - an
        # already-failed raw:/script:/action-plugin result has no such
        # normalization, so its chain stays "Action failed."
        # (#conditional_failure_segment).
        module_failed = hash["failed"]?.try(&.as_bool?) == true
        if changed_when
          changed_when_verdict = evaluate_changed_failed_when_clause(task, "changed_when", changed_when, substitutor, eval_context, host, hash, module_failed, defer_block)
          unless changed_when_verdict.nil?
            hash["changed"] = JSON::Any.new(changed_when_verdict)
            # TaskExecutor: result['changed_when_result'] = <verdict>
            # whenever changed_when: is set - 2.21's UnifiedTaskResult
            # exports the field on the success path too, so a registered
            # (and thus dumped) result carries it (live-verified vs 2.21.6:
            # a raw task with `changed_when: False` registers
            # changed,changed_when_result,failed,...). The loop AGGREGATE
            # never gets it - only each item result does.
            hash["changed_when_result"] = JSON::Any.new(changed_when_verdict)
          end
        end

        if failed_when
          failed_when_result = evaluate_changed_failed_when_clause(task, "failed_when", failed_when, substitutor, eval_context, host, hash, module_failed, defer_block)
          unless failed_when_result.nil?
            hash["failed"] = JSON::Any.new(failed_when_result)
            # TaskExecutor: result['failed_when_result'] = <verdict> whenever failed_when: is set
            hash["failed_when_result"] = JSON::Any.new(failed_when_result)
            # UnifiedTaskResult.set_failed_when_result suppresses the
            # result's existing exception for EVERY failed_when: evaluation
            # ("The use of any failed_when expression will suppress the
            # existing value of `exception`"), regardless of the verdict -
            # moving it under failed_when_suppressed_exception. 2.21 exports
            # that field for EVERY suppressed module failure - including a
            # fail_json result that never carried an `exception` key
            # (live-verified vs 2.21.6: a suppressed `fail:` register reads
            # changed,failed,msg,failed_when_result,
            # failed_when_suppressed_exception) - so synthesize the same
            # placeholder the real failure path uses when there is nothing
            # to move. The result's own `exception` key only ever holds
            # block-display mimicry text (the command plugin's errno line),
            # never a real traceback, and real's default
            # DISPLAY_TRACEBACK=[never] exports "(traceback unavailable)"
            # for EVERY suppressed ErrorSummary - so the moved value never
            # reaches the dump (live-verified vs 2.21.6, issue #1133: the
            # suppressed `php installer` failure dumps the placeholder).
            if module_failed
              hash.delete("exception")
              hash["failed_when_suppressed_exception"] = JSON::Any.new("(traceback unavailable)")
            end
            # A True verdict REPLACES the result's exception with a fixed
            # "A 'failed_when' expression evaluated to 'True'." event, so the
            # [ERROR] block shows that wording whatever the module did - on a
            # module failure the dumped msg stays the module's own
            # (live-verified vs 2.21.6, issue #1133: damianlewis.octobercms'
            # `php installer` missing-binary failure under a stdout
            # failed_when:). The detail marker hands the block its text; an
            # action-level failure's own _ansible_action_level marker
            # (assert:, whose replaced exception keeps the "Action failed."
            # middle) is left alone, while a plain module failure carries
            # none and keeps the "Module failed." middle segment the
            # module-failure chain uses.
            if failed_when_result && module_failed
              detail = "A 'failed_when' expression evaluated to 'True'."
              # That marker's display route takes _ansible_error_detail as the
              # WHOLE collapsed text after "Task failed: ", so an
              # already-failed action-level result needs the segment spelled
              # into it: real wraps the replacement event with the result's own
              # captured error class, giving "Task failed: Action failed: A
              # 'failed_when' expression evaluated to 'True'." for a failing
              # raw:/script: task exactly as for fail:/assert: (live-verified
              # vs 2.21.6).
              detail = "Action failed: #{detail}" if hash["_ansible_action_level"]?.try(&.as_bool?) == true
              hash["_ansible_error_detail"] = JSON::Any.new(detail)
            end
            # A module that did NOT fail has no module-side exception for the
            # verdict to replace: real's replacement is raised action-level
            # AFTER its retry loop, so the block reads "Task failed: Action
            # failed: A 'failed_when' expression evaluated to 'True'." even
            # when the task contributed a msg of its own (live-verified vs
            # 2.21.6 on debug:/stat:/command:/set_fact:/assert:, issue #1517)
            # and the dump keeps that msg, while a result with none gets the
            # raise's brief as its msg (UnifiedTaskResult's
            # _create_from_exception refills an empty msg). _ansible_action_level
            # would be wrong here: it makes the loop skip an until:/retries:
            # task's remaining attempts, but real still retries a failed_when:
            # verdict.
            if failed_when_result && !module_failed
              detail = "A 'failed_when' expression evaluated to 'True'."
              hash["_ansible_error_detail"] = JSON::Any.new(detail)
              hash["_ansible_failed_when_true"] = JSON::Any.new(true)
              msg_value = hash["msg"]?
              if msg_value.nil? || msg_value.as_s?.try(&.empty?)
                hash["msg"] = JSON::Any.new("Task failed: Action failed: #{detail}")
              end
            end
          end
        end
      end

      refill_unknown_error_msg(task, JSON::Any.new(hash))
    end

    # The task-level wrapper for Krikri.unknown_error_refill (whose own
    # comment carries the 2.21.6 rationale): it only supplies the
    # Action-vs-Module segment the result's producer decides.
    private def refill_unknown_error_msg(task : Task, result : JSON::Any) : JSON::Any
      Krikri.unknown_error_refill(result, no_module_result?(task))
    end

    # Whether this task's result is an ACTION result rather than one a
    # module produced - the same split as #conditional_failure_segment:
    # raw:/script: and the controller-only action plugins never set
    # UnifiedTaskResult's is_module flag, so their chains say "Action
    # failed." where a module's say "Module failed.".
    private def no_module_result?(task : Task) : Bool
      name = task.action_name || task.module_name
      NO_MODULE_RESULT_MODULES.includes?(name) || ActionPluginManager.skips_module_dispatch?(name)
    end

    # apply_changed_failed_when for a result produced while a batch group is
    # being BUILT - prepare_batch_step's controller-side failures, and a
    # group's real step results applied as the round trip returns. Both
    # happen before ANY member's result displays, so a raising clause's
    # [ERROR] chain is stashed on the result (printed by the display path
    # under this member's own banner) instead of being emitted here: an
    # earlier member's failure may halt the play before this one is ever
    # reached, and real then shows no block at all for it (issue #1764).
    private def apply_batch_build_changed_failed_when(task : Task, result : JSON::Any, vars_context : Hash(String, JSON::Any), host : Host) : JSON::Any
      apply_changed_failed_when(task, result, vars_context, host, defer_block: true)
    end

    # The task's effective `timeout:` limit in seconds, or nil when there
    # is none (keyword absent, or 0 - ansible-core's TASK_TIMEOUT default).
    # Parse-time inheritance (task > block > roles:-entry > play) has
    # already folded the outer levels into Task#timeout; a templated
    # value (Task#timeout_kw.expr) renders per host here. The second tuple
    # element is a pre-built failed-task result for a value that could
    # not be resolved to an integer (Ansible's post_validate conversion
    # error) or falls outside the alarm's 0..100000000 range - checked
    # by the caller BEFORE the failure is returned instead of a dispatch.
    private def resolve_task_timeout(task : Task, substitutor : VarSubstitutor) : {Int64?, JSON::Any?}
      if expr = task.timeout_kw.expr
        rendered = begin
          substitutor.substitute(expr)
        rescue ex
          raise ex unless keyword_render_failure?(ex)
          return {nil, keyword_failure_json(task_keyword_error("timeout", ex), task)}
        end
        return resolve_inherited_task_timeout(task, substitutor) if rendered == Krikri::OMIT_SENTINEL
        if period = rendered.strip.to_i64?
          return validate_task_timeout(period)
        end
        return {nil, task_timeout_conversion_failure(task, rendered)}
      end
      validate_task_timeout(task.timeout_kw.value)
    end

    # A templated timeout: resolving to omit resets to the inherited
    # block/play value (or no timeout) instead of failing int conversion.
    private def resolve_inherited_task_timeout(task : Task, substitutor : VarSubstitutor) : {Int64?, JSON::Any?}
      if expr = task.timeout_kw.inherited_expr
        rendered = begin
          substitutor.substitute(expr)
        rescue
          nil
        end
        if rendered && rendered != Krikri::OMIT_SENTINEL
          if period = rendered.strip.to_i64?
            return validate_task_timeout(period)
          end
          return {nil, task_timeout_conversion_failure(task, rendered)}
        end
      end
      validate_task_timeout(task.timeout_kw.inherited_value)
    end

    # ansible-core's alarm range for a task timeout: 0..100_000_000s
    # (0 disables the timeout); outside it the task fails its conversion.
    private TASK_TIMEOUT_MAX_SECONDS = 100_000_000_i64

    private def validate_task_timeout(period : Int64?) : {Int64?, JSON::Any?}
      return {nil, nil} unless period
      return {nil, task_timeout_invalid_result(period)} if period < 0 || period > TASK_TIMEOUT_MAX_SECONDS
      {period == 0 ? nil : period, nil}
    end

    # Whatever of the task's `timeout:` budget is left for the module
    # dispatch: the deadline was started BEFORE the action stage (real's
    # alarm is set once around all of handler.run, and the action plugin
    # - pause's sleep, synchronize's rsync - runs under it), so the
    # dispatch inherits the remainder. nil when the task carries no
    # timeout. Bounded below at 1s, mirroring
    # PluginManager.remaining_exec_timeout's own convention for an
    # already-exhausted budget.
    private def remaining_dispatch_timeout(task_deadline : Time::Instant?) : Int64?
      return nil unless task_deadline
      left = (task_deadline - Time.instant).total_seconds
      left < 1 ? 1_i64 : left.ceil.to_i64
    end

    # Runs the action-plugin dispatch under the task's `timeout:`
    # deadline - real's alarm covers the action plugin too
    # (ansible/executor/task_executor.py wraps handler.run, which
    # includes the action stage). The plugin runs in its own fiber; when
    # the deadline expires first, nil is returned (the caller produces
    # real's task-timeout failure) and the abandoned fiber is left to
    # finish harmlessly in the background - real's SIGALRM likewise only
    # unwinds the controller, leaving the action's child processes
    # running. pause: is the exception: it is deadline-aware itself (see
    # PauseActionPlugin) so its "Pausing for ..." console lines - which
    # real writes just before the alarm fires - survive on the timed-out
    # result, and it always beats this guard's own expiry.
    private def execute_action_with_deadline(task_deadline : Time::Instant?, &block : -> ActionResult) : ActionResult?
      return block.call unless task_deadline
      channel = Channel(ActionResult).new(1)
      spawn do
        begin
          channel.send(block.call)
        rescue
          # The task already returned its timeout result; a late failure
          # in the abandoned plugin fiber is discarded.
        end
      end
      left = (task_deadline - Time.instant).total_seconds
      select
      when result = channel.receive then result
      when timeout(left.seconds) then nil
      end
    end

    # A final action-plugin result that carries the `_task_timeout`
    # marker (PauseActionPlugin's own deadline kill, its console lines
    # aboard): converted to real's task-timeout failure shape while
    # keeping `_ansible_pause_console`, so the lines still print before
    # the [ERROR] block exactly like real's action plugin writing them
    # itself just before the alarm fired.
    private def action_plugin_timeout_result(final : JSON::Any, task_timeout : Int64?) : JSON::Any?
      return nil unless task_timeout
      return nil unless final.as_h?.try(&.has_key?("_task_timeout"))
      result = task_timeout_result(task_timeout, final.as_h["_ansible_pause_console"]?)
      # Marks the kill as ACTION-STAGE (the alarm fired inside the action
      # plugin, not the module dispatch) - ResultDisplay renders that
      # distinction as real's two-segment [ERROR] block.
      result.as_h["_ansible_action_stage_timeout"] = JSON::Any.new(true)
      result
    end

    # The failed task result ansible-core produces when a task outlives
    # its `timeout:` (TaskTimeoutError's ContributesToTaskResult
    # contribution, live-captured from 2.19.11):
    #   {"changed": false, "msg": "Task failed: Timed out after N
    #    second(s).", "timedout": {"frame": ..., "period": N}}
    # Deliberately NOT routed through apply_changed_failed_when: the
    # alarm raises inside handler.run, before failed_when:/changed_when:
    # are ever evaluated, so those keywords cannot reinterpret a run
    # that never produced a result (ignore_errors:/rescue: still apply
    # downstream, which this plain failed result preserves).
    # *console_lines* (an `_ansible_pause_console` array handed over from
    # a deadline-killed PauseActionPlugin) rides along so the display
    # prints the plugin's own console lines before the [ERROR] block,
    # exactly like real's action plugin writing them just before the
    # alarm fired.
    private def task_timeout_result(period : Int64, console_lines : JSON::Any? = nil) : JSON::Any
      result = JSON.parse({
        "changed"  => false,
        "failed"   => true,
        "msg"      => "Task failed: Timed out after #{period} second(s).",
        "timedout" => {
          "frame"  => "Configure `DISPLAY_TRACEBACK` to see a traceback on timeout errors.",
          "period" => period,
        },
      }.to_json)
      result.as_h["_ansible_pause_console"] = console_lines if console_lines
      # Registered order pinned to real's (TaskTimeoutError's
      # result_contribution dict leads the merged registered result):
      # timedout, failed, exception, msg, changed.
      Krikri.mark_failed_key_order(result, FAILED_KEY_ORDER_TIMEOUT)
      result
    end

    # A `timeout:` outside the alarm's supported range fails the task
    # with Ansible's own ValueError wording (live-captured from
    # 2.19.11: `timeout: -5` fails with "Task failed: Timeout -5 is
    # invalid, it must be between 0 and 100000000.") - and with NO
    # `timedout` key, since no alarm ever ran.
    private def task_timeout_invalid_result(value : Int64) : JSON::Any
      result = JSON.parse({
        "changed" => false,
        "failed"  => true,
        "msg"     => "Task failed: Timeout #{value} is invalid, it must be between 0 and 100000000.",
      }.to_json)
      Krikri.mark_failed_key_order(result, FAILED_KEY_ORDER_MSG_FIRST)
      result
    end

    # A templated `timeout:` that did not resolve to an integer is
    # Ansible's post_validate conversion failure ("Error processing
    # keyword 'timeout': The value 'X' could not be converted to
    # 'int'."). The fatal msg is Ansible's exact collapsed brief; the
    # [ERROR] chain is a best-effort approximation of real's three-link
    # one (real points its innermost link at the source VARIABLE's own
    # definition site, which would need per-value origin tracking this
    # engine does not have) - the middle link carries the timeout:
    # VALUE's own source position, exactly as real's does.
    private def task_timeout_conversion_failure(task : Task, rendered : String) : JSON::Any
      value_repr = "'" + rendered.gsub("\\", "\\\\\\\\").gsub("'", "\\\\'") + "'"
      conversion = KeywordMessage.conversion(value_repr, "int")
      brief = KeywordMessage.brief("timeout", conversion)
      result = JSON.parse({
        "changed"                     => false,
        "failed"                      => true,
        "msg"                         => brief,
        "_ansible_timeout_conversion" => JSON.parse({
          "conversion" => conversion,
          "origin"     => timeout_keyword_value_origin(task),
        }.to_json),
      }.to_json)
      Krikri.mark_failed_key_order(result, FAILED_KEY_ORDER_MSG_FIRST)
      result
    end

    # The `timeout:` VALUE's own column (the first non-space character
    # after the key's colon), same best-effort source scan
    # task_param_value_origin uses - real's middle chain link points
    # there, not at the key.
    private def timeout_keyword_value_origin(task : Task) : String?
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)
      if inline = mid_line_keyword_value(task, "timeout")
        return ErrorBlock.origin_context(path, inline[0] + 1, inline[1])
      end
      lines = File.read_lines(path)
      ((task.source_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        at = line.index("timeout:")
        next unless at
        next unless line[0...at].strip.empty?
        col = at + "timeout:".size
        while col < line.size && line[col] == ' '
          col += 1
        end
        return ErrorBlock.origin_context(path, idx + 1, col + 1)
      end
      nil
    end

    # Reads the `_task_timeout` marker a deadline-killed dispatch returns.
    private def marker_task_timeout(result : JSON::Any) : Int64?
      result.as_h?.try(&.["_task_timeout"]?.try(&.as_i64?))
    end

    # A failed `run_once:` task halts every OTHER host in the play too
    # (ansible-core's _process_pending_results: a failed run_once
    # result calls iterator.mark_host_failed(h) for every host in the
    # play except unreachable ones, so no host proceeds into later
    # tasks). Only the host that actually executed the task flows through
    # the normal display/stats path above - the others get no failed=
    # counter and no fatal line of their own, they simply stop (verified
    # against ansible-playbook 2.19.11: a run_once ansible.builtin.
    # fail in a 3-host play recaps failed=1 and no host reaches the next
    # task's banner).
    # force_halt skips the ignore_errors: check - for a dynamic
    # include_role:'s role-resolution failure, which Ansible halts
    # on unconditionally (live-verified vs 2.19.11: `failed=1 ignored=0`
    # even with ignore_errors: true on the include task).
    # *new_failure:* false when re-booking the halt a block's body/
    # rescue failure already earned (execute_block/execute_block_multi's
    # own end) - its @chain_pending_failures classification belongs to
    # that original failure, not to this moment, so it must survive the
    # temporary un-halt the rescue:/always: sections needed.
    # *ignore_errors:* lets a caller that already resolved the decision
    # (against the failed result, for the pre-post-validation rule) pass
    # it in instead of this method re-resolving blindly - nil resolves as
    # before.
    private def halt_if_failed(task : Task, host : Host, failed : Bool, result : JSON::Any? = nil, force_halt : Bool = false, new_failure : Bool = true, ignore_errors : Bool? = nil) : Nil
      resolved_ignore_errors = ignore_errors.nil? ? resolve_failure_ignore_errors(task, result, host: host) : ignore_errors
      return unless failed && (force_halt || !resolved_ignore_errors)

      @failed_task_info[host.name] = {task, result} if result
      book_failure_halt(host, new_failure)
      # Real's linear strategy treats a BYPASS_HOST_LOOP action's implied
      # run_once exactly like an explicit one for failure propagation
      # (`if (any_errors_fatal or run_once) and not ignore_errors:
      # mark_hosts_failed`): a pause whose arguments fail the argspec stops
      # the play for every host, and the hosts that never ran it carry no
      # stats, so the recap shows only the host that did (live-verified vs
      # 2.21.6, issue #2657).
      return unless bypass_host_loop_elected?(task)

      @hosts.each do |other|
        next if other.name == host.name
        next if @halted_hosts.includes?(other.name)
        next if @unreachable_hosts.includes?(other.name)
        book_failure_halt(other, new_failure)
      end
    end

    # Book a task failure's halt and classify it for abort_play?'s
    # max_fail_percentage: count: a failure that left a rescue:/always:
    # chain running is recorded in @chain_pending_failures (and never
    # counts), anything else counts and clears a stale classification
    # from an earlier, since-recovered failure episode.
    private def book_failure_halt(host : Host, new_failure : Bool = true) : Nil
      @halted_hosts.add(host.name)
      # A halt booked while handlers are flushing means the handler that
      # just ran failed (see @flush_halted_hosts), which stops the rest of
      # that flush for this host.
      @flush_halted_hosts.try &.add(host.name)
      return unless new_failure

      if @block_chain_depth > 0
        @chain_pending_failures.add(host.name)
      else
        @chain_pending_failures.delete(host.name)
      end
    end

    # While the yielded section runs, the host's block still owes a
    # rescue:/always: chain, so failures booking halts inside it don't
    # count toward max_fail_percentage: (see @chain_pending_failures) -
    # matching Ansible, where such a failure lands the host in
    # RESCUE/ALWAYS instead of being booked into _tqm._failed_hosts.
    private def with_pending_chain(&)
      @block_chain_depth += 1
      begin
        yield
      ensure
        @block_chain_depth -= 1
      end
    end

    private def inherit_when_condition(condition : String, condition_list : Array(String)?, tasks : Array(Task)?, non_string_clauses : Array(String)? = nil) : Nil
      return unless tasks

      tasks.each do |nested_task|
        existing = nested_task.when_condition

        if existing.nil? || existing.empty?
          nested_task.when_condition = condition
          nested_task.when_condition_list = condition_list if condition_list
        elsif existing != condition && !existing.starts_with?("(#{condition}) and ")
          nested_task.when_condition = "(#{condition}) and (#{existing})"
          if condition_list
            nested_task.when_condition_list = condition_list + (nested_task.when_condition_list || [existing])
          end
        end
        # A clause real refuses by type travels with the clause it belongs
        # to, so the child fails on the block's own wording (see
        # Task#non_string_when_clauses).
        nested_task.add_non_string_when_clauses(non_string_clauses)

        # A nested block: is transparent - push through to its own
        # children, same as print_skipped_tasks does for the skip path.
        if nested_task.block?
          inherit_when_condition(condition, condition_list, nested_task.block_tasks, non_string_clauses)
          inherit_when_condition(condition, condition_list, nested_task.rescue_tasks, non_string_clauses)
          inherit_when_condition(condition, condition_list, nested_task.always_tasks, non_string_clauses)
        end
      end
    end

    # `block_task`'s `when:` reaches its children the way Ansible's parent
    # chain does: as a merged condition string AND as the block's own
    # clauses, which the children - including the files their dynamic
    # includes load - evaluate individually (see
    # Task#block_inherited_when).
    private def inherit_block_when(block_task : Task, tasks : Array(Task)?) : Nil
      return unless tasks
      return if tasks.empty?
      condition = block_task.when_condition
      return unless condition

      chain = block_when_chain(block_task)
      return if chain.empty?
      inherited = BlockInheritedWhen.new(
        chain.size == 1 ? chain.first : chain.map { |clause| "(#{clause})" }.join(" and "),
        chain,
        block_when_origins(block_task))
      # The CHILDREN's condition list must keep the clauses SEPARATE (the
      # block's own clauses prepended to each child's), never just the merged
      # STRING: real evaluates the parent chain per child as INDEPENDENT
      # conditionals, each parent-chain clause its own templating operation
      # at its own recorded origin, so a fact read in the block's `when:`
      # warns once, Origin'd at the BLOCK's own when: value token - the same
      # block for every child, deduplicated to one (afpacket.devops_tools,
      # issues #1130 and #1144; live-verified vs 2.21.6). A child that only
      # got the merged string re-read the fact under its OWN when: site
      # instead, printing one mislabeled INJECT_FACTS_AS_VARS block per
      # child, Origin'd at each child's when: token. A block with a when:
      # list already carries the full accumulated list (outer clauses
      # prepended by its own parent's inheritance); a scalar-when block has
      # none, so its own chain stands in.
      inherit_when_condition(condition, block_task.when_condition_list || chain, tasks,
        block_task.non_string_when_clauses)
      tasks.each { |nested_task| nested_task.block_inherited_when = inherited }
    end

    # The clauses `block_task` itself contributes to its children: its own
    # when: clauses, with any chain the block inherited from an ENCLOSING
    # block stripped back off (inherit_when_condition prepends that chain
    # to when_condition_list, so the tail is the block's own).
    private def block_when_chain(block_task : Task) : Array(String)
      own = block_task.when_condition_list ||
            (block_task.when_condition ? [block_task.when_condition.as(String)] : [] of String)
      outer = block_task.block_inherited_when.try(&.conditions)
      return own unless outer && own.size > outer.size
      own[outer.size..]
    end

    private def block_when_origins(block_task : Task) : Hash(String, {String, Int32, Int32})?
      outer = block_task.block_inherited_when.try(&.origins)
      own = conditional_clause_origins(block_task, "when", block_when_chain(block_task))
      return outer || own unless outer && own
      merged = outer.dup
      own.each { |clause, origin| merged[clause] = origin }
      merged
    end

    # The load-time variable view a dynamic include_tasks: hands the file
    # it loads, matching ansible's `variable_manager.get_vars(play=play,
    # task=task)` in load_list_of_tasks: play vars, the play's vars_files,
    # play-wide role layers, the task's own role vars and the include
    # statement's vars - extra-vars last. Without it a nested
    # `import_tasks: "{{ f }}.yml"` inside an included file only saw the
    # statement's own vars and -e, never the play's (live-verified vs
    # 2.21.6).
    private def include_parse_vars(task : Task) : Hash(String, JSON::Any)
      vars = Hash(String, JSON::Any).new
      vars["playbook_dir"] = JSON::Any.new(File.expand_path(@playbook_dir))
      @all_role_defaults.each { |key, value| vars[key] = value }
      task.role_defaults.try { |defaults| defaults.each { |key, value| vars[key] = value } }
      @play_vars.each { |key, value| vars[key] = value }
      include_parse_vars_files(vars)
      @all_role_vars.each { |key, value| vars[key] = value }
      task.role_vars.try { |role_vars| role_vars.each { |key, value| vars[key] = value } }
      task.vars.each { |key, value| vars[key] = value }
      @extra_vars.each { |key, value| vars[key] = value }
      vars
    end

    private def include_parse_vars_files(vars : Hash(String, JSON::Any)) : Nil
      return if @vars_files.empty?
      dir = File.expand_path(@vars_files_dir)
      @vars_files.each do |candidates|
        candidates.each do |candidate|
          # NOTE (#3299 follow-up, deliberately NOT reuse-hoisted):
          # temp is rebuilt per candidate because a found candidate
          # merges its file into *vars* (below) and extra-vars overlay
          # it - a substitutor hoisted above the loop would alias a
          # stale temp. Reuse needs restructuring (overlay once +
          # set_variable refresh on merge), left for a dedicated change.
          temp = vars.dup
          @extra_vars.each { |key, value| temp[key] = value }
          rendered = begin
            VarSubstitutor.new(vars: temp).substitute(candidate)
          rescue
            candidate
          end
          next if rendered.includes?("{{")
          found = PlaybookParser.vars_files_candidate_paths(rendered, dir).find { |path| File.file?(path) }
          next unless found
          RoleLoader.load_vars_file(found).each { |key, value| vars[key] = value }
          break
        end
      end
    end

    # The ambient Play an include directive's loaded tasks are parsed
    # against: the include statement's own become/become_user (what this
    # engine has always propagated to the tasks it loads) with the
    # statement's `apply:` mapping overriding, the way Ansible's implicit
    # apply-Block (task_include.py's build_parent_block) would give its
    # children block-level defaults that the task's own keyword beats.
    private def include_inherited_play(task : Task) : Play
      inherited = Play.new("", "")
      inherited.block_connection = task.block_connection
      if apply_become = task.include_apply_become
        inherited.become = apply_become
      else
        inherited.become = task.become_kw.value?
        # A loaded task is a real task of its own, so its play context
        # re-templates the become-family keywords it inherited - and a
        # top-level fact read there prints its INJECT_FACTS_AS_VARS block
        # Origin'd at the BLOCK that wrote the value, not at the loaded
        # task's own file (which holds no such line). The include statement
        # carries that template and its recorded token, so hand both down
        # (issue #2107: Comcast.sdkman's block-level become:/become_user:
        # around a dynamic include printed nothing for either keyword).
        inherited.become_expr = task.become_kw.expr
        inherited.become_invalid = task.become_kw.invalid
      end
      inherited.become_user = task.include_apply_become_user || task.become_kw.user
      inherited.become_flags = task.include_apply_become_flags || task.become_kw.flags
      inherited.become_method = task.include_apply_become_method || task.become_kw.method
      inherited.inherited_keyword_origins = task.inherited_keyword_origins.try(&.dup)
      # An unconvertible apply: become: is the implicit block's own value,
      # so it shadows the ambient one and fails the loaded tasks at its own
      # token (issue #1497).
      if task.include_apply_become_written?
        inherited.become_invalid = task.include_apply_become_invalid
        if origin = task.include_apply_become_origin
          inherited.record_keyword_origin("become", origin)
        end
      end
      # apply: is the nearest parent, then (for a static import_role: only)
      # the statement's own keyword, then the statement's parents.
      inherited.no_log_scope = task.include_apply_no_log_scope ||
                               (task.is_static_import? ? task.no_log_own_scope : nil) ||
                               task.no_log_parent_scope
      inherited.check_mode = task.include_apply_check_mode
      inherited.check_mode_expr = task.include_apply_check_mode_expr
      inherited.templated_keywords = task.parent_templated_keywords
      if applied = task.include_apply_templated_keywords
        inherited.templated_keywords = inherited.templated_keywords.merge(applied)
      end
      inherited.run_once_expr = task.run_once_expr
      inherited.any_errors_fatal_expr = task.any_errors_fatal_expr
      # `throttle:` is parent-inherited in real too, and every task a static
      # import_role: expands to is queued (and converted) under its own
      # banner - so the statement's effective value has to reach the loaded
      # tasks instead of leaving them with none (issue #2663).
      inherited.throttle_value = task.throttle_value
      # A role statement this play loads at RUN time resolves its bare name
      # against the collection scope the statement was parsed under - real's
      # IncludeRole hands RoleInclude its own collections list, and
      # _ensure_default_collection heads it with the default collection
      # (issue #2820). The executor only has the task, so the statement
      # carries that value.
      inherited.default_collection = task.include_role_kw.default_collection
      inherited
    end

    # The per-task half of that merge, applied once the include has
    # actually loaded its tasks: the apply-Block's vars (only as a default -
    # an included task's own vars: still wins) and its when: (prepended to
    # each task's own, the same short-circuit order inherit_when_condition
    # already gives a real block's children). become/become_user/check_mode
    # never reach this method - the parser resolved them through
    # #include_inherited_play while the tasks were being parsed.
    private def apply_include_attrs(task : Task, loaded : Array(Task)) : Nil
      if apply_vars = task.include_apply_vars
        loaded.each do |loaded_task|
          apply_vars.each { |key, value| loaded_task.vars[key] = value unless loaded_task.vars.has_key?(key) }
        end
      end
      if apply_when = task.include_apply_when
        inherit_when_condition(apply_when, task.include_apply_when_list, loaded)
      end
      # The enclosing BLOCK's `when:` rides Ansible's parent chain into the
      # tasks a dynamic include loads, so each of them evaluates it too -
      # which is where real prints the deprecation a block-level fact read
      # raises (issue #990). A STATIC import is excluded: the parser already
      # merged its own when: into the loaded tasks at parse time.
      unless task.is_static_import?
        if inherited = task.block_inherited_when
          inherit_when_condition(inherited.condition, inherited.conditions, loaded)
          loaded.each { |loaded_task| loaded_task.block_inherited_when = inherited }
        end
      end
      # Ansible's module_defaults context is a RUNTIME stack: an
      # include_tasks: inside a defaults-carrying block applies those
      # defaults to the tasks it loads, though no parse-time pass ever
      # saw them (agaffney.synology_dsm's wrapper block hands its
      # synology_dsm_api_request base_url to login.yml, issue #399).
      unless task.effective_module_defaults.empty?
        PlaybookParser.apply_module_defaults(loaded, task.effective_module_defaults)
      end
      # delegate_to: is a parent-inherited attribute in ansible-core, so the
      # statement's own value rides down to the tasks it loads. The parser
      # applies that to a STATIC import's file at parse time; a file reached
      # through a dynamic include_tasks:/include_role: is only ever seen
      # here. Without it the child ran on the play host: the round's
      # nl2go.hetzner_firewall delegates its template reads to the controller
      # from templates/main.yml, so the tasks that file's own include_tasks:
      # loaded ran on testhost and escalated there instead of on the
      # delegated controller (issue #2327). Same fill-the-gap rule as the
      # parser's - a child's own delegate_to: wins.
      if delegate_to = task.delegate_to
        PlaybookParser.propagate_delegate_to_descendants(loaded, delegate_to)
      end
      apply_inherited_bool_keywords(task, loaded)
    end

    # Ansible's include/import statement is the implicit parent Block of
    # every task it loads, so the boolean keywords it carries - its own, or
    # the play-level values it inherited - ride down to those children
    # unless they wrote their own. A role's tasks are loaded at RUN time,
    # even for a static import_role:, so the parser's apply_play_run_once/
    # apply_play_any_errors_fatal passes never saw them: a play-level
    # `run_once: true` ran the imported role on every host, and an
    # unconvertible play-level value let its tasks run instead of failing
    # the first one (live-verified vs 2.21.6, issues #1467 and #1465). The
    # same holds for an unconvertible become: inherited from the play, an
    # enclosing block or the include's own import_role: line (issue
    # #1497).
    private def apply_inherited_bool_keywords(statement : Task, loaded : Array(Task)) : Nil
      apply_inherited_invalid_keywords(statement.inherited_invalid, loaded)
      origins = statement.inherited_keyword_origins
      become_invalid, become_origin = if statement.include_apply_become_written?
                                        {statement.include_apply_become_invalid, statement.include_apply_become_origin}
                                      else
                                        {statement.become_kw.invalid, origins.try(&.["become"]?)}
                                      end
      apply_inherited_bool_keywords(loaded,
        become_invalid, become_origin,
        statement.run_once?, statement.run_once_invalid, origins.try(&.["run_once"]?),
        statement.any_errors_fatal_invalid, origins.try(&.["any_errors_fatal"]?))
    end

    # The unconvertible values the statement inherited reach the loaded
    # tasks too, unless a nearer writer in the loaded file shadows them.
    private def apply_inherited_invalid_keywords(outer : Hash(String, InheritedKeyword), tasks : Array(Task)) : Nil
      return unless outer.each_value.any?(&.value)
      tasks.each do |loaded_task|
        merged = loaded_task.inherited_invalid.dup
        outer.each { |keyword, entry| merged[keyword] = entry if entry.value && !merged.has_key?(keyword) }
        loaded_task.inherited_invalid = merged
        {loaded_task.block_tasks, loaded_task.rescue_tasks, loaded_task.always_tasks}.each do |children|
          children.try { |list| apply_inherited_invalid_keywords(outer, list) }
        end
      end
    end

    private def apply_inherited_bool_keywords(tasks : Array(Task), become_invalid : String?, become_origin : {String, Int32, Int32}?,
                                              run_once : Bool, run_once_invalid : String?, run_once_origin : {String, Int32, Int32}?,
                                              any_errors_fatal_invalid : String?, any_errors_fatal_origin : {String, Int32, Int32}?) : Nil
      tasks.each do |loaded_task|
        # A dynamically loaded task inherits the become: its include
        # statement carries, which is either the ambient play/block default
        # or an import_role: line's own value (real applies that to every
        # task it inlines and never validates the statement itself).
        unless loaded_task.become_kw.explicit?
          loaded_task.become_kw.invalid = become_invalid
          inherit_keyword_origin(loaded_task, "become", become_origin)
        end
        unless loaded_task.run_once_explicit?
          loaded_task.run_once = run_once
          loaded_task.run_once_invalid = run_once_invalid
          inherit_keyword_origin(loaded_task, "run_once", run_once_origin)
        end
        unless loaded_task.any_errors_fatal_explicit?
          loaded_task.any_errors_fatal_invalid = any_errors_fatal_invalid
          inherit_keyword_origin(loaded_task, "any_errors_fatal", any_errors_fatal_origin)
        end
        [loaded_task.block_tasks, loaded_task.rescue_tasks, loaded_task.always_tasks].each do |children|
          children.try do |list|
            apply_inherited_bool_keywords(list, become_invalid, become_origin, run_once, run_once_invalid, run_once_origin,
              any_errors_fatal_invalid, any_errors_fatal_origin)
          end
        end
      end
    end

    # The keyword failure chain's lower links belong at the line that
    # actually wrote an inherited value; a loaded task's own file never
    # holds one (see keyword_value_origin).
    private def inherit_keyword_origin(task : Task, keyword : String, origin : {String, Int32, Int32}?) : Nil
      return unless origin
      task.record_keyword_origin(keyword, origin)
    end

    # Expands a block:-wrapped handlers/main.yml entry into its own
    # block_tasks, so a task's `notify:` naming the INNER task's name
    # (not the outer block's) resolves correctly - Ansible flattens
    # block-nested handlers the same way. Found via robertdebock.rsyslog,
    # whose handlers/main.yml wraps its real handler purely to add
    # rescue-time diagnostics:
    #
    #   - name: Restart rsyslog block
    #     block:
    #       - name: Restart rsyslog
    #         ansible.builtin.service: {name: "{{ rsyslog_service }}", state: restarted}
    #     rescue:
    #       - name: Get rsyslog journal logs after service restart failure
    #         ...
    #
    # `notify: Restart rsyslog` (the inner task) used to abort the whole
    # run with HandlerNotFoundError - handler_answers_to?/HandlerRunner
    # only ever compared against the flat top-level handler.name, never
    # recursing into a block-type handler's own block_tasks.
    #
    # Verified live against ansible-core 2.19.4 and 2.21.3 (both
    # agree) before writing this, since the obvious guess (teach
    # HandlerRunner to run a rescue-wrapped sub-block) turns out to be
    # WRONG:
    #   - Only block: members are flattened into notify-able handlers.
    #     rescue:/always: members are NOT flattened and are NOT
    #     individually notify-able either - completely inert for handler
    #     purposes. Confirmed live: notifying a rescue: task's own name
    #     directly still raises "handler not found".
    #   - The enclosing block's OWN name is never a valid notify target
    #     ("The requested handler 'Restart rsyslog block' was not
    #     found...").
    #   - Notifying a flattened member runs ONLY that one task - sibling
    #     block: tasks do not run alongside it, and rescue: does NOT fire
    #     even when the notified task itself fails (confirmed live:
    #     `rescued=0` in the recap; the run just fails fatally). So this
    #     method deliberately drops rescue_tasks/always_tasks entirely
    #     rather than flattening them too - they never become part of
    #     the flat handler list at all, matching that real "not found"/
    #     never-runs behavior exactly.
    #   - A block-level when: DOES apply to each flattened child
    #     (confirmed live: `when: false` on the block skips the notified
    #     inner handler with a normal `skipping:` line) - handled here
    #     via the same #inherit_when_condition helper #execute_block
    #     already uses for its own (different) when:-inheritance corner
    #     case.
    #
    # become:/become_user: need no extra handling - parse_block_task
    # (playbook_parser/blocks.cr) already resolves those onto every block_tasks/
    # rescue_tasks/always_tasks entry at PARSE time (ambient save/
    # restore around the three child-list parses). Block-level when:/
    # vars:/role context are the two runtime-only exceptions
    # (#execute_block applies them just-in-time via
    # #inherit_when_condition/#propagate_role_context right before
    # running block_tasks) - since this flatten bypasses #execute_block
    # entirely for a handler-block, both must be applied explicitly here
    # instead, before the block's own Task object (and its now-orphaned
    # rescue_tasks/always_tasks) is discarded for good.
    #
    # Nesting a block: inside a block: used as a handler is a genuine
    # ansible-core parse-time error ("Using a block as a handler is not
    # supported") - this recurses through such a case instead of
    # replicating that error, a deliberately more lenient (never a worse
    # divergence) simplification.
    # Re-applies --tags/--skip-tags/never selection to a task list that
    # only exists at RUN time - the file or role an
    # include_tasks:/include_role: just loaded. The play's own list was
    # filtered once before the executor started; Ansible applies the
    # identical rules to every dynamically loaded task too (a `never`
    # task in an included file stays out, `--skip-tags` reaches it, and
    # `tagged`/`untagged` see its tags), with the include statement's
    # inherited context (play/block/roles:-entry/import tags - NOT its
    # own declared tags: real Ansible gives dynamic includes' children
    # only the parent-chain tags) plus its `apply: {tags:}` mapping as
    # the inherited set. Loading the included file also stamps each
    # loaded statement's own context, so a nested include inside it
    # propagates correctly on the next pass.
    #
    # A HANDLER's load (statement.tag_exempt?) skips selection entirely:
    # Ansible never tag-filters handlers - a `never`-tagged handler runs
    # when notified under a plain invocation, and tasks a handler
    # include_tasks:'s keep running under `--tags zzz` (live-verified vs
    # 2.19.11). The exemption is stamped onto everything that load pulled
    # in so a nested include below a handler stays exempt as well.
    private def filter_runtime_loaded(loaded : Array(Task), statement : Task) : Array(Task)
      # Real builds the include's implicit apply-Block right here, at run
      # time, so its reserved-tagnames warning (if any) prints per
      # execution, before the "included:" line - a skipped include never
      # reaches this point and stays silent (live-verified vs 2.21.6).
      if apply_tags = statement.include_apply_tags
        if (origin = statement.include_apply_tags_origin)
          PlaybookParser.emit_reserved_tagnames(apply_tags, origin[0], {origin[1], origin[2]})
        end
      end

      if statement.tag_exempt?
        mark_tag_exempt(loaded)
        return loaded
      end

      inherited = statement.inherited_tags.dup
      if apply_tags = statement.include_apply_tags
        inherited.concat(apply_tags)
      end
      Krikri::TagFilter.apply(loaded, Krikri::RunOptions.run_tags, Krikri::RunOptions.skip_tags, inherited, keep_static_imports: true)
    end

    # Recursive tag-exemption stamp - see filter_runtime_loaded.
    private def mark_tag_exempt(tasks : Array(Task)) : Nil
      tasks.each do |task|
        next if task.tag_exempt?
        task.tag_exempt = true
        mark_tag_exempt(task.block_tasks || [] of Task)
        mark_tag_exempt(task.rescue_tasks || [] of Task)
        mark_tag_exempt(task.always_tasks || [] of Task)
      end
    end

    # Real loads a task's ACTION plugin lazily, right before the task's own
    # banner - before its `when:` is even evaluated, so a skipped task warns
    # too (live-verified vs ansible-core 2.21.6) - and a controller-side
    # action plugin importing from a deprecated ansible.module_utils or
    # ansible.errors path warns there. The linear/free strategy does this
    # load for EVERY task it iterates, block children included, so a
    # `when:`-guarded block holding a patch task still warns exactly like a
    # top-level one (issue #1207: juju4.squid's ansible.posix.patch sits in
    # such a block). Emitting it at each banner site puts the lines where
    # real prints them, once per run (Display dedups the text). Handler
    # flushes are left alone: real's handler pass never performs this
    # pre-load, so a skipped handler warns nothing there.
    #
    # What real imports is decided by the action name AS WRITTEN and the
    # task's collections scope, not by the module its bare spelling
    # ultimately resolves to: bare `k8s:` with no `collections:` keyword
    # resolves its MODULE through every installed collection but runs on
    # the `normal` action plugin, so kubernetes.core.k8s's action plugin
    # (and its three `_text` deprecations) never loads - issue #1352.
    private def emit_action_plugin_import_deprecations(task : Task) : Nil
      return if @in_handler_flush
      written = task.action_name || task.module_name
      return unless CollectionIndex.action_plugin_in_scope?(written, task.collection_scope)
      ModuleUtilsDeprecations.action_plugin_text_import_deprecation_texts(
        task.module_name, CollectionIndex.module_provider_version(task.module_name, @playbook_dir)).each do |text|
        Krikri::ResultDisplay.emit_core_deprecation(text)
      end
    end

    private def run_task_list(tasks : Array(Task), host : Host) : Nil
      ensure_grouped(tasks)

      tasks.each do |nested_task|
        break if @halted_hosts.includes?(host.name)
        # end_role: skip the ended role's remaining tasks silently (no
        # banner - execute_task's own check would skip the body but the
        # banner below would still print).
        next if role_ended_for_host?(nested_task, host)
        # Same silent-pre-banner treatment for the per-host dependency
        # dedup (issue #320): a re-occurrence whose identity the host
        # already ran produces nothing at all, banner included - and a
        # fully-skipped task's empty banner is exactly the shape this
        # next line exists to avoid.
        next if role_dep_dedup_skipped_for_host?(nested_task, host)

        # A nested block: is transparent - like Ansible, a named
        # block gets no "TASK [...]" banner of its own, only its members
        # do (execute_task already dispatches straight to execute_block,
        # which prints its own children's banners via this same
        # run_task_list). include_tasks: is NOT transparent -
        # Ansible (and execute_include_tasks below) still shows a banner
        # for the include statement itself, so it keeps the banner here.
        # Found benchmarking prometheus.prometheus.alertmanager round
        # 134: a block-with-a-name nested inside another block (`_common`'s
        # "Download binary {{ }}"/"Verify checksum of {{ }}") printed a
        # spurious empty banner before its real children ran - this path
        # lacked the same block? dispatch run_task_batch (the multi-host
        # counterpart) already had.
        if nested_task.block?
          execute_task(nested_task, host)
          next
        end

        # A static import_role: (Task#is_static_import) is likewise
        # transparent - no banner of its own, only the included role's
        # own tasks (see is_static_import's own comment).
        if nested_task.include_role? && nested_task.is_static_import?
          execute_task(nested_task, host)
          next
        end

        emit_action_plugin_import_deprecations(nested_task)
        # free/host_pinned's dequeue-time refusal of a bypass-host-loop
        # action - before the banner, like real (issue #1810).
        check_free_strategy_bypass_host_loop!(nested_task)
        # free/host_pinned's lazily-printed banner - this is the per-host
        # path free runs every task through, so the same meta: deferral
        # run_task_batch's banner site documents applies here (issue #1500).
        unless free_strategy? && nested_task.meta?
          Krikri::OutputBanner.banner("#{task_banner_kind} [#{render_task_display_label(nested_task, host)}]")
          print_task_path(nested_task)
        end
        # The same queue-time conversion run_task_batch performs: this
        # per-host list runs the tasks a single-host include_role:/
        # import_role: loaded (and a block's children), which real queues
        # under their own banners before evaluating any of their keywords
        # - so a bad `throttle:` ends the run here (issue #2663).
        validate_throttle!(nested_task, [host])
        execute_task(nested_task, host)
      end
    end

    # "TASK" or, while a HANDLER's own include_tasks: subtree runs,
    # "RUNNING HANDLER" - real's callback prints every banner inside a
    # handler flush as "RUNNING HANDLER [...]", including tasks pulled
    # in by the include and anything THEY in turn include (live-verified
    # vs 2.19.11); outside that subtree it is always "TASK".
    private def task_banner_kind : String
      @in_handler_flush ? "RUNNING HANDLER" : "TASK"
    end

    # Runs an include_tasks: task. Unlike import_tasks (spliced into the
    # task list at parse time), this is resolved now: the file path may be
    # templated, and when:/loop: apply to the include statement itself
    # (gating/repeating the whole included set) rather than to each
    # included task individually.
  end
end
