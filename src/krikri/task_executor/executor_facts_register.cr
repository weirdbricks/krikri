require "./executor"

module Krikri
  class TaskExecutor
    # Ansible's gather_facts action puts this key in the gather result
    # (`result['ansible_facts']['_ansible_facts_gathered'] = True`).
    # ansible-core's `_facts_gathered_for_host` gates `--gathering smart`
    # on it, and it is what lets one engine's fact cache warm the other's.
    # Present in the nested `ansible_facts` dict, absent from the
    # top-level fact vars (ansible's clean_facts -> strip_internal_keys).
    FACTS_GATHERED_MARKER = "_ansible_facts_gathered"

    # The `when:` an import_playbook: entry carried, stamped onto the
    # play's tasks/handlers by the parser (Task#included_play_when).
    # real's PlaybookInclude stores it as the play's _included_conditional
    # and PlayIterator copies it onto the implicit Gathering Facts task,
    # so an import gated off does not gather either (live-verified vs
    # 2.21.6: `when: false` over a child with default gathering prints a
    # `skipping:` line for Gathering Facts too, skipped=2). The executor
    # is built from the play's flattened lists, so this is the only way
    # the conditional reaches the gather path. Handlers carry the marker
    # without the condition (real does not gate them), covering a child
    # play that has only handlers.
    private def included_play_when : Array(String)?
      @tasks.each do |task|
        if when_items = task.included_play_when
          return when_items
        end
      end
      @handlers.each do |handler|
        if when_items = handler.included_play_when
          return when_items
        end
      end
      nil
    end

    # One host whose import_playbook: when: evaluated false: real's
    # skipped callback prints the bare line and the recap counts it.
    private def report_gathering_skip(host : Host) : Nil
      if Krikri::Oneline.enabled?
        puts "#{host.name} | SKIPPED".colorize(:cyan)
      else
        puts "skipping: [#{host.name}]".colorize(:cyan)
      end
      @results[host.name]["skipped"] += 1
    end

    private def gather_facts_for_all_hosts : Nil
      # --gathering smart: a host whose facts this run already collected
      # (in an earlier play, via the shared run-scoped store) is not
      # queried again. Under the default `implicit` mode every play
      # re-gathers (merging over the shared store), matching
      # ansible-playbook's own default - a playbook that deliberately
      # re-gathers after a reboot or a package install must keep seeing
      # fresh facts, which is exactly why this is opt-in rather than a
      # silent default flip.
      #
      # Under --gathering smart the pre-seeding in the constructor means
      # a host covered by a still-warm persisted fact cache already has
      # facts in @facts, so gathered_facts_for? excludes it here too -
      # that is what makes a warm rerun show `ok=0`/no banner for a
      # fully-cached host instead of always re-gathering. The cache is
      # READ for every gathering mode (see the constructor);
      # `implicit` still gathers over it, matching ansible-playbook.
      targets = if @smart_gathering
                  @hosts.reject { |host| gathered_facts_for?(host) }
                else
                  @hosts
                end

      # Nothing to do: every host was gathered by an earlier play. Skip
      # the task banner entirely rather than printing an empty one.
      return if targets.empty?

      Krikri::OutputBanner.banner("TASK [Gathering Facts]")
      # The implicit facts task is a real task to the profile_tasks
      # callback (its own recap row, live-verified), banner or no banner.
      Krikri::ProfileTasks.record_task_start(Krikri::ProfileTasks::FACTS_TASK_IDENTITY, "Gathering Facts")
      # Real -vv labels the implicit facts task's `task path:` with the
      # play's own location, not a task line.
      if Krikri::RunOptions.verbosity >= 2 && (file = @play_source_file) && @play_source_line > 0
        puts "task path: #{File.expand_path(file)}:#{@play_source_line}"
      end

      # PlaybookInclude's when: is evaluated on this implicit task before
      # any fact is collected, so a gated-off import prints the skip line
      # here too. partition_by_when shares the per-clause strict
      # evaluation (and failure display) with ordinary tasks.
      if when_items = included_play_when
        condition_task = Task.new("Gathering Facts", "gather_facts")
        condition_task.when_condition = when_items.join(" and ")
        condition_task.when_condition_list = when_items
        run_hosts, skip_hosts = partition_by_when(condition_task, targets)
        skip_hosts.each { |host| report_gathering_skip(host) }
        targets = run_hosts
        return if targets.empty?
      end

      # The implicit task is queued before any other, so real's
      # dispatch-time `throttle:` conversion runs here first.
      validate_gather_throttle!(targets)

      # A host the pre-upload pass already found unreachable must NOT get
      # a second live SSH attempt here - ansible-playbook only ever
      # tries the connection once (inside this very task, since Gathering
      # Facts *is* its first task) and reports that single failure as
      # unreachable=1/failed=0. Retrying produces a second, redundant
      # connection failure that used to get booked as "failed" here AND
      # THEN as "unreachable" again when run_task_batch's own
      # @unreachable_hosts check hit the play's first real task -
      # doubling the recap for what Ansible counts once. Found via
      # GROG.reboot going DIVERGENT on a dead kata VM: crystal's warm
      # recap showed `unreachable=1 failed=1` against Ansible's
      # `unreachable=1 failed=0`.
      live_targets = targets.reject { |host| @unreachable_hosts.includes?(host.name) }

      outcomes = Hash(String, {Bool, String?, Bool}).new
      # Bounded by @forks, same as the per-task fan-out below: the `10`
      # this used to hardcode predates --forks, so `--forks 50` still
      # gathered 10 at a time and `--forks 1` (asked for precisely to get
      # strictly one-host-at-a-time behavior, e.g. to debug a flaky host)
      # still got 10-way concurrency here.
      max_parallel = Math.min(live_targets.size, @forks)
      max_parallel = 1 if max_parallel < 1
      gate = Channel(Nil).new(max_parallel)
      max_parallel.times { gate.send(nil) }
      done = Channel(Nil).new

      live_targets.each do |host|
        spawn do
          gate.receive
          outcomes[host.name] = gather_facts_for_host(host)
        ensure
          gate.send(nil)
          done.send(nil)
        end
      end

      live_targets.size.times { done.receive }

      # SSH transport error detail per host whose gather failed at the
      # transport level THIS pass - feeds the unreachable report's msg.
      fresh_ssh_errors = Hash(String, String).new

      targets.each do |host|
        # A host this pass just DISCOVERED to be unreachable (the facts
        # plugin's own failure was an SSH transport failure, not a module
        # failure) is remembered in @unreachable_hosts - the run-scoped
        # set shared across plays - so later plays report every task
        # against it as unreachable instead of re-attempting a connection
        # that just failed. Booked below exactly like a host the
        # pre-upload pass already knew about: same line, same counters,
        # same halt. Without this, a host that dies between runs (the
        # pre-upload pass short-circuits on the host-state cache without
        # touching the network, so nothing else ever notices) kept
        # running the whole play as generic task failures - found via
        # robertdebock.common's warm rerun against a host the cold run
        # had killed: ansible-playbook recap'd `unreachable=1
        # failed=0` and halted the host at Gathering Facts, this engine
        # booked `failed=2` and ran on.
        if outcomes[host.name]?.try(&.[2])
          @unreachable_hosts << host.name
          fresh_ssh_errors[host.name] = outcomes[host.name][1] || ""
        end
      end

      # Unreachable hosts report FIRST: a refused connection completes
      # long before a successful gather, so ansible's result order puts
      # the fatal line ahead of the successful hosts' ok lines
      # (live-verified vs ansible-core 2.19.11).
      unreachable_reported = Set(String).new
      targets.each do |host|
        next unless @unreachable_hosts.includes?(host.name)
        # Same wording/shape as report_unreachable's own banner - this
        # IS that host's unreachable report, just booked from the
        # Gathering Facts task instead of a later one, matching
        # Ansible's single-event recap for a host that never connects.
        # A transport failure discovered HERE carries this attempt's
        # own ssh error; a host the pre-upload pass already knew about
        # carries that pass's recorded one. A play-level
        # `ignore_unreachable:` reaches this implicit task too (real's
        # setup task inherits every play keyword), so the report is
        # booked ok+ignored and the host stays in the play (issue #1680).
        report_unreachable(nil, host, fresh_ssh_errors[host.name]? || @unreachable_ssh_errors[host.name]?, no_log: gather_no_log?(host), ignore: @play_ignore_unreachable)
        # An ignored unreachable never enters ansible's `_unreachable_hosts`,
        # so later tasks and plays must retry the connection rather than
        # repeat this result - drop the host from the run-scoped set the
        # pre-upload pass/this gather just filled.
        @unreachable_hosts.delete(host.name) if @play_ignore_unreachable
        # Remember every host this pass already reported: an ignored one
        # leaves the set above but still owes no separate ok/failed result.
        unreachable_reported << host.name
      end

      targets.each do |host|
        next if unreachable_reported.includes?(host.name)

        success, error_message = outcomes[host.name]

        facts_result = @facts_results[host.name]?
        success_skipped = facts_result ? (facts_result["skipped"]?.try(&.as_bool?) == true) : false
        if success
          if facts_result
            # The result's own warnings (the setup-argument pops' "Not
            # passing subset(...)" notes among them) print ahead of the
            # status line like every module result's; the bare discovery
            # note is skipped while its fuller doclink line has already
            # printed at gather time.
            ResultDisplay.emit_result_warnings(facts_result) unless Krikri::Oneline.enabled?
            facts_result.as_h?.try(&.delete("_ansible_discovery_warning"))
          end
          if success_skipped && facts_result
            # Every FACTS_MODULES entry skipped: the gather_facts action
            # marks the whole result skipped with "The following modules
            # were skipped: ..." behind it (issue #3117), so the implicit
            # task reports the skip line and books skipped=1 like any
            # skipped task.
            report_gathering_skip(host)
          elsif Krikri::Oneline.enabled? && facts_result
            # The oneline callback renders the WHOLE setup result as the
            # host's line (`host | SUCCESS => {...facts...}`, live-
            # verified) - the default callback's bare `ok: [host]` is not
            # what oneline prints.
            Krikri::Oneline.display_result(host, facts_result, module_name: "setup", no_log: gather_no_log?(host))
          else
            puts "ok: [#{host.name}]".colorize(:green)
          end
          # A successful implicit Gathering Facts task DOES count as ok=1 in
          # the recap - ansible-core 2.19.11 recaps ok=2 for facts + one
          # command task, ok=1 for a task-less play, and ok=4 for 2 gathers +
          # 2 debug tasks (all verified live, cache-free: with this box's
          # ambient ANSIBLE_GATHERING=smart + a warm fact cache Ansible
          # silently SKIPS Gathering Facts on a rerun - no banner, no recap
          # contribution - which is how the "facts never count" model was
          # once wrongly inferred from a masked rerun). A FAILED implicit
          # setup still counts failed=1 and halts the host, and an explicit
          # `setup:` task counts normally.
          # An all-skipped gather (every FACTS_MODULES entry skipped, issue
          # #3117) booked skipped=1 in report_gathering_skip above instead -
          # real's recap shows skipped=1/ok=0 there (live-verified vs 2.21.6).
          @results[host.name]["ok"] += 1 unless success_skipped
        else
          if missing_message = @facts_modules_missing[host.name]? || @facts_parallel_failures[host.name]?
            # The action raises this on the CONTROLLER before any module
            # runs, so real prints the collapsed single "Task failed:"
            # segment with NO Origin (the implicit task has no source
            # position of its own) over the standard fatal line
            # (live-verified vs 2.21.6, issue #2898; the same shape books
            # an unconvertible ansible_facts_parallel, issue #3117).
            message = "Task failed: #{missing_message}"
            ErrorBlock.emit(ErrorBlock::Node.new(message))
            puts_gather_fatal(host, "#{ResultDisplay.python_json_dump(JSON.parse({"changed" => false, "msg" => message}.to_json))}")
          elsif (wrapper_result = @facts_module_failure_results[host.name]?)
            # The gather_facts action books every failed fact module under
            # failed_modules and reports "Action failed: The following
            # modules failed to execute: ..." with one Sub-Event per module
            # (issue #3117) - the same chain ResultDisplay renders for an
            # explicit gather_facts: task, minus the Origin the implicit
            # task has no source position for. The task's own warnings ride
            # the result exactly like the success path's.
            ResultDisplay.emit_result_warnings(wrapper_result)
            wrapper_result.as_h?.try(&.delete("_ansible_discovery_warning"))
            ResultDisplay.emit_gather_module_failure_chain(wrapper_result)
            puts_gather_fatal(host, "#{ResultDisplay.gather_fatal_dump(wrapper_result)}")
          elsif (undefined = @facts_no_log_failures[host.name]?) && undefined.message == error_message
            report_gather_no_log_undefined(host, undefined)
          elsif (value_failure = @facts_keyword_value_failures[host.name]?) && value_failure[0].message == error_message
            report_gather_keyword_failure(host, value_failure[0], value_failure[1])
          elsif missing = @facts_interpreter_missing[host.name]?
            interp, remote, dash_shell = missing
            # Ansible prints a full failed-setup block for a missing
            # module interpreter (cause chain, sub-event box, fatal line
            # with the failed_modules payload) - not the generic two-line
            # failure report. The fatal line gets the red tint like every
            # neighbouring fatal line; the block's other lines stay plain.
            report_lines = Krikri::FactsGatherer.interpreter_missing_report(host.name, interp, host.connection_host, remote, dash_shell).split("\n")
            fatal_line = report_lines.pop
            report_lines.each { |line| puts line }
            if gather_no_log?(host)
              puts_gather_fatal(host, "")
            else
              puts fatal_line.colorize(:red)
            end
          elsif (play_become_failure = gather_play_become_failure_message) && play_become_failure == error_message
            # The implicit task has no source position of its own, so real
            # prints the bare "Task failed." segment, then the keyword and
            # conversion links Origin'd at the play's become: value
            # (live-verified vs 2.21.6, issue #1497).
            origin = @play_become_origin.try { |source| ErrorBlock.origin_context(source[0], source[1], source[2]) }
            ErrorBlock.emit(ErrorBlock::Node.new("Task failed.")
              .with_chain(ErrorBlock::DIRECT_CAUSE, true,
                ErrorBlock::Node.new("Error processing keyword 'become'.", source_context: origin)
                  .with_chain(ErrorBlock::DIRECT_CAUSE, true,
                    ErrorBlock::Node.new("The value '#{@play_become_invalid}' could not be converted to 'bool'.", source_context: origin))))
            puts_gather_fatal(host, "#{ResultDisplay.python_json_dump(JSON.parse({"changed" => false, "msg" => play_become_failure}.to_json))}")
          elsif (keyword_failure = @facts_connection_keyword_failures[host.name]?) && keyword_failure.message == error_message
            # ansible's PlayContext post-validation failure: the implicit
            # task has no source position of its own, so the collapsed
            # chain prints "Task failed." bare, then the failing keyword
            # link Origin'd at the variable's defining site
            # (live-verified vs 2.21.6, issue #1419).
            ErrorBlock.emit(ErrorBlock::Node.new("Task failed.")
              .with_chain(ErrorBlock::DIRECT_CAUSE, true,
                ErrorBlock::Node.new("Error processing keyword '#{keyword_failure.keyword}': #{keyword_failure.conversion}",
                  source_context: keyword_failure.origin)))
            puts_gather_fatal(host, "#{keyword_failure_message_json(keyword_failure)}")
          elsif (port_failure = @facts_port_failures[host.name]?) && error_message && error_message == TaskKeywordError.message_for("port", "The value #{port_failure} could not be converted to 'int'.")
            # Like become:, the implicit task has no source position of its
            # own, so the outer "Task failed." link is bare and the keyword
            # and conversion links point at the play's `port:` value token.
            origin = @play_port_origin.try { |source| ErrorBlock.origin_context(source[0], source[1], source[2]) }
            ErrorBlock.emit(ErrorBlock::Node.new("Task failed.")
              .with_chain(ErrorBlock::DIRECT_CAUSE, true,
                ErrorBlock::Node.new("Error processing keyword 'port'.", source_context: origin)
                  .with_chain(ErrorBlock::DIRECT_CAUSE, true,
                    ErrorBlock::Node.new("The value #{port_failure} could not be converted to 'int'.", source_context: origin))))
            puts_gather_fatal(host, "#{ResultDisplay.python_json_dump(JSON.parse({"changed" => false, "msg" => error_message}.to_json))}")
          elsif error_message && error_message.includes?(PluginManager::BECOME_METHOD_EMPTY)
            # The become-method failure dies in real's task executor
            # (become_loader's ValueError) before any module runs: the
            # [ERROR] block is the collapsed single "Task failed." segment
            # with NO Origin (the implicit task has no source position)
            # and the fatal carries {"changed": false, "msg": ...} exactly
            # like a regular task's (live-verified vs 2.19.11, issue #395).
            # Use #includes? instead of == to handle any minor formatting
            # differences in the error message while still detecting the
            # become method failure condition.
            ErrorBlock.emit(ErrorBlock::Node.new("Task failed.")
              .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(PluginManager::BECOME_METHOD_EMPTY)))
            puts_gather_fatal(host, "{\"changed\": false, \"msg\": \"Task failed: #{PluginManager::BECOME_METHOD_EMPTY}\"}")
          elsif error_message && gather_become_failure_message?(error_message)
            # A local gather whose sudo refuses before the setup module runs
            # is real's connection-level become failure: one collapsed
            # "Task failed." segment and the standard fatal line (the
            # implicit task has no source position of its own).
            ErrorBlock.emit(ErrorBlock::Node.new(error_message))
            puts_gather_fatal(host, "#{ResultDisplay.python_json_dump(JSON.parse({"changed" => false, "msg" => error_message}.to_json))}")
          elsif error_message && gather_resolution_failure_message?(error_message)
            # Ansible's gather-time connection/shell-plugin resolution
            # failure is a plain one-line [ERROR] with no Origin and no
            # cause chain, then the standard fatal line (live-verified vs
            # 2.19.11 for an inventory-set ansible_connection, a play
            # `connection:` keyword and a leaked role default alike; 2.21.6
            # for an unknown ansible_shell_type) - not the generic
            # "failed: / Error gathering facts:" pair.
            ErrorBlock.emit(ErrorBlock::Node.new(error_message))
            puts_gather_fatal(host, "{\"changed\": false, \"msg\": \"#{error_message}\"}")
          else
            if gather_no_log?(host)
              puts_gather_fatal(host, "")
            else
              puts "failed: [#{host.name}]".colorize(:red)
              puts "  Error gathering facts: #{error_message}".colorize(:red)
            end
          end
          @results[host.name]["failed"] += 1
          # A failed implicit setup halts the host like any failed task -
          # ansible-playbook runs none of the play's tasks on it afterwards.
          book_failure_halt(host)
        end
      end
    end

    # Runs the facts plugin against one host and stores whatever it
    # returns in @facts[host.name]. Returns {success, message,
    # unreachable} - stats/display are handled by the caller afterward,
    # in deterministic host order, not here. `unreachable` is true only
    # when the plugin's failure was an SSH transport failure (the
    # `unreachable` marker interpret_remote_result stamps on exactly
    # those), which the caller books as UNREACHABLE instead of a plain
    # failed task.
    private def gather_facts_for_host(host : Host) : {Bool, String?, Bool}
      TimingProfile.measure("execute.facts", "execute.facts") do
        gather_facts_for_host_measured(host)
      end
    end

    # The failure message for a host whose effective ansible_connection
    # (the host's own var, a play's leaked role defaults, or the play's
    # `connection:` keyword - the same merged context the implicit gather
    # runs under) resolves to no connection plugin (see
    # PluginManager.connection_plugin_not_found?) or to a Python plugin
    # this engine cannot execute (connection_plugin_unsupported? -
    # ansible-core's winrm/psrp included, which are never dialled over
    # ssh), or whose connection cannot be built because ansible_shell_type
    # names no shell plugin (see ShellTypeSetting), or nil when the
    # connection is one of this engine's own transports - including
    # "unset", which the executor's local/ssh default covers.
    private def connection_resolution_failure_message(host : Host, vars_context : Hash(String, JSON::Any)) : String?
      conn_type = vars_context["ansible_connection"]?.try(&.as_s?)
      if conn_type
        # The gather's own vars_context is the host's vars plus the play's
        # role layers, so it carries no `playbook_dir` magic var the way a
        # task's does: without the fallback the playbook-adjacent
        # `connection_plugins/` is never searched here and a plugin Ansible
        # resolves reads as "was not found" (issue #1658: a plugin in the
        # playbook's own connection_plugins/ must fail as unexecutable, not
        # as missing, before the first task ever runs).
        dir = PluginManager.playbook_dir_from(vars_context)
        dir = source_root if dir.nil? && source_root != "."
        return PluginManager.connection_plugin_execution_failure(conn_type) if PluginManager.connection_plugin_unsupported?(conn_type, dir)
        return "Task failed: the connection plugin '#{conn_type}' was not found" if PluginManager.connection_plugin_not_found?(conn_type, dir)
      end

      # Real resolves the shell plugin while building the connection, i.e.
      # AFTER the connection plugin itself resolved - so an unrecognized
      # ansible_shell_type fails even the implicit setup task (issue #2879).
      shell_plugin_failure_message(vars_context)
    end

    private def gather_become_failure_message?(message : String) : Bool
      message.starts_with?("Task failed: #{PluginManager::BECOME_PREMATURE_END}") ||
        message.starts_with?("Task failed: #{BecomeMessages::CHOWN_FAILURE}")
    end

    # Whether *message* is the gather failure
    # connection_resolution_failure_message produced - a "Task failed: the
    # connection plugin 'X' ..." wording or the shell-plugin refusal. All
    # print in the one-line [ERROR] shape (no Origin, no cause chain)
    # Ansible's own gather-time resolution failure uses.
    private def gather_resolution_failure_message?(message : String) : Bool
      message.starts_with?("Task failed: the connection plugin '") ||
        ShellTypeSetting.refusal_message?(message) ||
        message.starts_with?("Task failed: Invalid become method specified")
    end

    # The effective ansible_python_interpreter for the implicit setup
    # task: the gather's context already carries the play's whole var
    # stack, which is what ansible's setup task resolves the interpreter
    # from too, and krikri stores the role layers unrendered, so the value
    # may itself be Jinja (e.g. "{{ pypy_dir }}/bin/python").
    private def effective_python_interpreter(host : Host, vars_context : Hash(String, JSON::Any)) : String?
      raw = vars_context["ansible_python_interpreter"]?
      return nil unless raw

      rendered = render_task_var_value(raw, vars_context, host.name)
      value = rendered.as_s?
      return nil unless value && !value.empty?
      value
    end

    # "Plugin execution failed on remote" alone hides WHY the plugin
    # died - the kata round of 2026-09-10 (36/36 roles) failed facts
    # with a bare exit 127 because the guest image lacked
    # libxml2.so.2, and only manual SSH reproduced the loader error.
    # Surface the plugin's own stderr so the cause is visible at the
    # point of failure.
    #
    # An UNREACHABLE result is reported differently: ansible composes
    # that msg from the ssh transport's own error (report_unreachable
    # wraps the detail this returns), and the transport-unreachable wire
    # shape already carries it in stderr. A warm plugin-state cache
    # skips the upload-verification round trip, so a broken connection
    # first surfaces as interpret_remote_result's generic msg while
    # ssh's "Connection closed by ..." line sits in stderr - reporting
    # the generic msg verbatim hides the cause ansible shows (issue
    # #1659). When ssh printed nothing at all, ansible's msg ends with
    # the empty "... over ssh:" tail, so the generic msg must not stand
    # in for the missing detail (issue #2106). Public as a spec seam.
    def self.facts_failure_message(result : JSON::Any) : String
      stderr = result["stderr"]?.try(&.as_s?)
      unreachable = result["unreachable"]?.try(&.as_bool?) == true
      if unreachable
        return stderr.try(&.strip) || ""
      end
      msg = result["msg"]?.try(&.as_s) || "Unknown error"
      # The transport-unreachable shape carries the ssh stderr inside its
      # msg already (ansible's [ERROR] block shows just the Task failed
      # line there, no stderr section - issue #887's rejected-user
      # gather), so only module-level failures get the stderr dump.
      if stderr && !stderr.empty? && !unreachable
        msg += "\n  stderr: #{stderr.strip.lines[0, 10].join("\n  stderr: ")}"
      end
      msg
    end

    # The play's `port:` keyword as the implicit Gathering Facts task sees
    # it: {port, nil} when convertible, {nil, repr} when the int conversion
    # refuses it, {nil, nil} when unset/unrenderable. A templated value
    # renders against the gather's own pre-first-task vars, the same way
    # its connection variables do.
    private def gather_play_port_resolution(vars_context : Hash(String, JSON::Any)) : {Int32?, String?}
      if invalid = @play_port_invalid
        return {nil, invalid}
      end
      if number = @play_port
        return {number, nil}
      end
      return {nil, nil} unless expr = @play_port_expr
      begin
        PortKeyword.from_json(render_keyword_port_expr(expr, vars_context))
      rescue
        {nil, nil}
      end
    end

    # The implicit Gathering Facts task as far as no_log: is concerned: it
    # inherits the play's value like any task (issue #2970).
    private def gather_no_log_task : Task?
      return nil unless scope = @play_no_log_scope
      task = Task.new("Gathering Facts", "gather_facts")
      scope.apply(task)
      task
    end

    private def gather_no_log?(host : Host) : Bool
      return false unless task = gather_no_log_task
      resolve_task_no_log(task, gather_connection_var_layers(host)[0])
    end

    private def puts_gather_fatal(host : Host, dump : String) : Nil
      if gather_no_log?(host)
        dump = %({"censored": #{ResultDisplay::NO_LOG_CENSORED_MESSAGE.to_json}, "changed": false})
      end
      puts "fatal: [#{host.name}]: FAILED! => #{dump}".colorize(:red)
    end

    private def report_gather_no_log_undefined(host : Host, error : TaskKeywordError) : Nil
      origin = gather_no_log_task.try { |task| keyword_value_origin(task, "no_log") }
      cause_msg = ResultDisplay.emit_no_log_undefined_warning(origin, error.conversion)
      ErrorBlock.emit(ErrorBlock::Node.new("Task failed.")
        .with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(cause_msg, source_context: origin)))
      puts_gather_fatal(host, "")
    end

    # The first of *keywords* the play wrote with a value real refuses,
    # recorded for the report, or nil.
    private def gather_play_keyword_failure(host : Host, keywords : Tuple) : String?
      keywords.each do |keyword|
        next unless entry = @play_invalid_keywords[keyword]?
        next unless raw = entry.value
        error = case keyword
                when "no_log"   then NoLogKeywordError.new(raw)
                when "debugger" then KeywordChoicesError.new(keyword, raw, PlaybookParser::DEBUGGER_CHOICES_TEXT)
                when "ignore_errors", "ignore_unreachable"
                  KeywordBoolReprError.new(keyword, raw)
                else KeywordBooleanError.new(keyword, raw)
                end
        @facts_keyword_value_failures[host.name] = {error, entry}
        return error.message
      end
      nil
    end

    # The implicit task has no source position, so the chain opens with a
    # bare "Task failed." and only the play's value token is labeled. The
    # debugger refusal is a single link: real raises it as one error rather
    # than chaining a conversion under the keyword.
    private def report_gather_keyword_failure(host : Host, error : TaskKeywordError, entry : InheritedKeyword) : Nil
      origin = entry.origin.try { |source| ErrorBlock.origin_context(source[0], source[1], source[2]) }
      keyword_message = "Error processing keyword '#{error.keyword}'."
      cause = if error.is_a?(KeywordChoicesError)
                ErrorBlock::Node.new("Error processing keyword '#{error.keyword}': #{error.conversion}", source_context: origin)
              else
                ErrorBlock::Node.new(keyword_message, source_context: origin)
                  .with_chain(ErrorBlock::DIRECT_CAUSE, true,
                    ErrorBlock::Node.new(error.conversion, source_context: origin))
              end
      result = {"changed" => false, "msg" => error.message}.to_json
      if error.is_a?(NoLogKeywordError)
        ResultDisplay.emit_no_log_invalid_warning(origin, error.conversion)
        result = {"censored" => ResultDisplay::NO_LOG_CENSORED_MESSAGE, "changed" => false}.to_json
      end
      ErrorBlock.emit(ErrorBlock::Node.new("Task failed.").with_chain(ErrorBlock::DIRECT_CAUSE, true, cause))
      puts "fatal: [#{host.name}]: FAILED! => #{ResultDisplay.python_json_dump(JSON.parse(result))}".colorize(:red)
    end

    # The fatal message for the implicit Gathering Facts task when the
    # play's own become: is a literal boolean() refuses, or nil. Real
    # fails the inherited FieldAttribute conversion there like any task's
    # (see boolean_keyword_invalid_error); the value's Python repr is what
    # the message quotes.
    private def gather_play_become_failure_message : String?
      invalid = @play_become_invalid
      return nil unless invalid
      TaskKeywordError.message_for("become", "The value '#{invalid}' could not be converted to 'bool'.")
    end

    # Resolves the become settings the implicit Gathering Facts task
    # inherits. The ansible_become*/ansible_* vars outrank the play's
    # keywords exactly as they do for a regular task (ansible's
    # TaskExecutor._set_become_plugin and the become plugin's option
    # precedence), and become_user defaults to root.
    private def gather_become_settings(host : Host, vars_context : Hash(String, JSON::Any)) : {Bool, String?, String?, String?}
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      become = if raw = vars_context["ansible_become"]?
                 decided = ansible_become_var_boolean(raw, substitutor)
                 decided.nil? ? @play_become : decided
               else
                 @play_become
               end
      return {false, nil, nil, nil} unless become

      become_user = gather_become_value(vars_context, substitutor, "become_user", @play_become_user)
      become_user = "root" if become_user.nil? || become_user.empty?
      flags = gather_become_value(vars_context, substitutor, "become_flags", @play_become_flags)
      method = gather_become_value(vars_context, substitutor, "become_method", @play_become_method)

      {become, become_user, flags, method}
    end

    # One become option: the ansible_* variable when set, otherwise the
    # play keyword, which real templates strictly and fails the task on.
    private def gather_become_value(vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor, keyword : String, written : String?) : String?
      if raw = vars_context["ansible_#{keyword}"]?
        if value = ansible_become_var_string(raw, substitutor)
          return value
        end
      end
      return nil unless written
      begin
        substitutor.substitute(written, strict: true)
      rescue e : UndefinedVariableError
        origin = @play_become_keyword_origins[keyword]?.try { |source| ErrorBlock.origin_context(source[0], source[1], source[2]) }
        raise ConnectionKeywordError.new(keyword, e.message || "", origin)
      end
    end

    # The fatal message for a Gathering Facts task whose become is
    # enabled and whose `ansible_become_method` var resolves to
    # None/empty (see check_task_become_method's own comment for the
    # ansible mechanics, issue #395), or nil when the gather proceeds.
    # The become flag follows ansible's TaskExecutor._set_become_plugin
    # order: an `ansible_become` var (when set and convertible) wins,
    # otherwise the play's `become:` keyword. The method var is read
    # from the same three layers the implicit task's vars would carry
    # here - play-wide exported role vars (highest) > play vars >
    # inventory host vars.
    private def facts_become_method_failure(host : Host) : String?
      context = host.vars.dup
      @play_vars.each { |key, value| context[key] ||= value }
      @all_role_vars.each { |key, value| context[key] = value }
      @dyn_public_vars.each { |key, value| context[key] = value }

      substitutor = VarSubstitutor.new(vars: context, host_name: host.name)
      become = if raw = context["ansible_become"]?
                 decided = ansible_become_var_boolean(raw, substitutor)
                 decided.nil? ? @play_become : decided
               else
                 @play_become
               end
      return nil unless become

      raw = context["ansible_become_method"]?
      return nil unless ansible_var_truthy?(raw)
      return nil unless (method_raw = raw)

      rendered = render_task_var_value(method_raw, context, host.name)
      value = rendered.raw
      return nil unless value.nil? || (value.is_a?(String) && value.empty?)

      "Task failed: #{PluginManager::BECOME_METHOD_EMPTY}"
    end

    # The var layers the implicit gather task resolves its connection
    # keywords against, lowest precedence first: role defaults < inventory
    # host vars < play vars < vars_files < role vars < -e extra vars. That
    # is build_vars_context's ladder minus the block/task tiers and the
    # runtime ones (registered results, facts), none of which can exist
    # before the play's first task has run. Each layer's own defining
    # positions ride along so a failing keyword's Origin can point where
    # ansible points it (the variable's definition).
    private def gather_connection_var_layers(host : Host) : {Hash(String, JSON::Any), Hash(String, VarOrigin)}
      context = Hash(String, JSON::Any).new
      origins = Hash(String, VarOrigin).new
      merge_var_layer(context, origins, @all_role_defaults, @all_role_default_origins)
      merge_var_layer(context, origins, @dyn_public_defaults, @dyn_public_default_origins)
      merge_var_layer(context, origins, host.vars, host.var_origins)
      merge_var_layer(context, origins, @play_vars, @play_var_origins)
      # vars_files sit above play vars and below role vars; the implicit
      # gather task sees them too (live-verified vs 2.21.6: a vars_file's
      # `ansible_password: "{{ vault_missing }}"` fails Gathering Facts
      # with the Origin at the file's own line).
      unless @vars_files.empty?
        merge_var_layer(context, origins, load_vars_files(host), @vars_files_origins_cache[vars_files_cache_key(host)]?)
      end
      merge_var_layer(context, origins, @all_role_vars, @all_role_var_origins)
      merge_var_layer(context, origins, @dyn_public_vars, @dyn_public_var_origins)
      merge_var_layer(context, origins, @extra_vars, @extra_var_origins)
      {context, origins}
    end

    # The connection-keyword failure that stops the implicit Gathering
    # Facts task, or nil. ansible post-validates PlayContext for the
    # implicit setup task exactly like a regular one, so a role's
    # exported `ansible_password: "{{ vault_ansible_password }}"` kills
    # the gather before any facts module runs (issue #1419,
    # jedimt.authorized_keys - ansible's fatal vs krikri's ok). See
    # check_task_connection_password for the regular-task path.
    private def gather_connection_password_failure(host : Host, context : Hash(String, JSON::Any),
                                                   origins : Hash(String, VarOrigin)) : ConnectionKeywordError?
      key = connection_password_var_key(context)
      return nil unless key
      text = context[key]?.try(&.as_s?)
      return nil unless text && connection_password_template?(text)

      begin
        VarSubstitutor.new(vars: context, host_name: host.name).substitute(text, strict: true)
      rescue e : UndefinedVariableError
        return ConnectionKeywordError.new("password", e.message || "", var_origin_error_context(origins[key]?))
      end
      nil
    end

    # The fatal line's JSON payload for that failure, in ansible's own key
    # order (changed, msg) and Python json.dumps separators.
    private def keyword_failure_message_json(error : ConnectionKeywordError) : String
      ResultDisplay.python_json_dump(JSON.parse({
        "changed" => false,
        "msg"     => error.message,
      }.to_json))
    end

    private def gather_facts_for_host_measured(host : Host) : {Bool, String?, Bool}
      # The play's whole var stack, not just the host's inventory vars:
      # ansible merges the play's static roles (defaults AND vars/main.yml),
      # the play's own vars and its vars_files into every task's vars before
      # the first one runs, so the implicit setup task resolves its
      # connection from them too. vinealvees.general_configs (issue #811)
      # lives on the role-default layer: its `ansible_connection:
      # network_cli` makes ansible gather over the network connection and
      # fail the gather. tecnativa.hetzner_rescue_installimage (issue #2150)
      # lives on the role-vars layer: its `ansible_port: 22` outranks the
      # inventory's 2322, so ansible dialed 22 and went UNREACHABLE while a
      # gather that saw only the inventory port reached the host.
      vars_context, origins = gather_connection_var_layers(host)

      # The implicit setup task runs under the play's connection too: the
      # play-level `connection:` keyword fills in only where no
      # ansible_connection var (the host's own, here) already does -
      # Ansible's vars-vs-keyword rule keeps an inventory-set connection
      # var above the play keyword (live-verified vs 2.19). Without this
      # a play `connection: local` still ssh'd out just to gather facts
      # before its local tasks ever ran.
      if play_connection = @connection
        vars_context["ansible_connection"] ||= JSON::Any.new(play_connection)
      end

      # The implicit setup task inherits the play's own become: keyword, and
      # real post-validates it on the PlayContext before resolving the
      # connection plugin, the become plugin or any connection keyword
      # (they all sit later in PlayContext's fattribute order) - an
      # unconvertible value therefore IS the gather's failure (issue
      # #1497).
      # no_log:/check_mode:/diff: are post-validated before become:.
      if message = gather_play_keyword_failure(host, {"no_log", "check_mode", "diff"})
        return {false, message, false}
      end

      if (no_log_task = gather_no_log_task) && (error = no_log_keyword_error(no_log_task, vars_context))
        @facts_no_log_failures[host.name] = error
        return {false, error.message, false}
      end

      if play_become_failure_message = gather_play_become_failure_message
        return {false, play_become_failure_message, false}
      end

      # ansible post-validates the implicit setup task's PlayContext
      # BEFORE resolving its connection plugin, so a connection keyword
      # whose own value fails to render is the failure the gather reports
      # (issue #1419) - not the plugin resolution below.
      if keyword_failure = gather_connection_password_failure(host, vars_context, origins)
        @facts_connection_keyword_failures[host.name] = keyword_failure
        return {false, keyword_failure.message, false}
      end

      # The play's `port:` keyword reaches the implicit setup task as an
      # inherited Base field attribute: an unconvertible value fails the
      # gather here (Task.post_validate runs after PlayContext's own
      # connection keywords), and a convertible one is the port the fact
      # collection dials - real's setup task connects like any other.
      keyword_port, keyword_port_invalid = gather_play_port_resolution(vars_context)
      if keyword_port_invalid
        @facts_port_failures[host.name] = keyword_port_invalid
        return {false, TaskKeywordError.message_for("port", "The value #{keyword_port_invalid} could not be converted to 'int'."), false}
      end
      # The Task attributes follow every PlayContext one. run_once: is absent:
      # real gathers facts and fails on it only at the next task.
      if message = gather_play_keyword_failure(host, {"ignore_errors", "ignore_unreachable", "any_errors_fatal", "debugger"})
        return {false, message, false}
      end
      if keyword_port
        vars_context[ConnectionSettings::KEYWORD_PORT_VAR] = JSON::Any.new(keyword_port.to_i64)
      end

      # Ansible resolves the connection plugin for the implicit setup
      # task too - an unresolvable ansible_connection fails Gathering
      # Facts with "the connection plugin 'X' was not found" instead of
      # attempting SSH (the silent fallback below reported a bogus
      # UNREACHABLE for what Ansible reports as a plain failure).
      if (conn_msg = connection_resolution_failure_message(host, vars_context))
        return {false, conn_msg, false}
      end

      # Real resolves the become plugin for the implicit setup task as
      # well (it is a real task carrying the play's become settings), and
      # a role's vars/main.yml is exported to every task in the play -
      # Gathering Facts included - at very high precedence. A role var
      # like `ansible_become_method: '{{ check.something if check is
      # defined else None }}'` therefore templates to None there and
      # fails the gather with "Task failed: A non-empty plugin name is
      # required." before any facts module runs (adarnimrod.
      # openbsd-bootstrap on ubuntu, issue #395: ansible's Gathering
      # Facts fatal vs krikri's ok).
      if (method_msg = facts_become_method_failure(host))
        return {false, method_msg, false}
      end

      # The gathering action resolves its fact modules from FACTS_MODULES
      # (the `ansible_facts_modules` variable outranks ANSIBLE_FACTS_MODULES,
      # default ['smart'] -> ansible.legacy.setup) and dispatches every one
      # of them, so a name that resolves nowhere fails the gather with the
      # loader's own message - krikri always ran setup and reported ok
      # (issue #2898).
      # The play's own `gather_subset:`-style keywords are not task args,
      # and the implicit task cannot carry `network_os:`, so the resolution
      # here only sees the var layers (plus a play var's ansible_network_os).
      # The keywords DO reach the dispatch plan like task args though: real
      # copies them onto the implicit setup task's args (play_iterator.py),
      # where _get_module_args pops the setup-specific ones off every
      # non-setup fact module - with the "Not passing subset(...)" warnings
      # (issue #3117). The native values ride alongside because the pop
      # warnings render the value the way the play keyword post-validated
      # it (a `gather_subset: min` keyword is the LIST ['min'] in real).
      gather_task_args = Hash(String, String).new
      gather_native_args = Hash(String, JSON::Any).new
      unless @gather_subset.empty?
        gather_task_args["gather_subset"] = @gather_subset.join(",")
        gather_native_args["gather_subset"] = JSON.parse(@gather_subset.to_json)
      end
      # gather_timeout/fact_path: the other two play keywords
      # Ansible forwards into its implicit setup call.
      if gather_timeout = @gather_timeout
        gather_task_args["gather_timeout"] = gather_timeout.to_s
        gather_native_args["gather_timeout"] = JSON::Any.new(gather_timeout)
      end
      if fact_path = @fact_path
        gather_task_args["fact_path"] = fact_path
        gather_native_args["fact_path"] = JSON::Any.new(fact_path)
      end
      entries, facts_modules_error = FactsModules.dispatch_entries(gather_task_args, gather_native_args, nil, source_root,
        check_mode: @check_mode, verbosity: @verbosity, vars: vars_context)
      if facts_modules_error
        @facts_modules_missing[host.name] = facts_modules_error
        return {false, facts_modules_error, false}
      end

      # The gather_facts action runs its fact modules under async_wrapper
      # whenever `parallel` (the ansible_facts_parallel var for this
      # implicit task) resolves truthy - and defaults to True for more than
      # one module. An unconvertible value is the action's strict-boolean
      # TypeError, raised on the controller before any module runs.
      parallel_var = vars_context["ansible_facts_parallel"]?
      gather_async = if parallel_var && !parallel_var.raw.nil?
                       # nil is the conversion FAILURE, distinct from a
                       # converted false (which just picks the serial form).
                       if (converted = strict_boolean_value(parallel_var)).nil?
                         message = boolean_value_error(parallel_var)
                         @facts_parallel_failures[host.name] = message
                         return {false, message, false}
                       end
                       converted
                     else
                       (entries.try(&.as_a?).try(&.size) || 0) > 1
                     end

      # If this gathers over SSH the wire payload needs
      # ansible_connection=local, so decide that up front and serialize
      # once, instead of serializing, parsing and re-serializing just to
      # inject one key afterwards. The gather's context is this host's
      # own, so it resolves the connection from vars first: -e extra vars
      # outrank the inventory's ansible_connection there, exactly as
      # #local_connection? has to for the dispatch below.
      remote = PluginManager.remote_execution?("facts", host, vars_context, context_first: true)
      wire_vars = vars_context
      if remote
        wire_vars = vars_context.dup
        wire_vars["ansible_connection"] = JSON::Any.new("local")
      end

      # ansible_python_interpreter: a fact is NOT the source of this flat
      # magic var, for a local connection either. Ansible only ever gets
      # it from a variable layer (inventory/play/role vars) or from its
      # own implicit-localhost seed (`_create_implicit_localhost`,
      # mirrored in inventory_parser), and `clean_facts` strips every
      # `ansible_.*_interpreter` fact before namespacing, so neither
      # `ansible_python_interpreter` nor `ansible_facts.python_interpreter`
      # exists for a target that does not pin one (live-verified vs
      # 2.21.6; buluma.debug's `debug: var: vars`, issue #2291). Which
      # interpreter this gather RUNS under is a separate question, still
      # forwarded below as the setup module's own parameter.
      params = Hash(String, String).new
      gather_task_args.each { |key, value| params[key] = value }
      params["_first_gather"] = first_gather_for_host?(host).to_s
      # The gather_facts ACTION's own call marker (the failure wrappers key
      # off it) and its FACTS_MODULES dispatch plan, per issue #3117.
      params["_facts_action_call"] = "true"
      entry_list = entries.try(&.as_a?) || [] of JSON::Any
      params["_facts_modules"] = entry_list.to_json
      params["_ansible_gather_async"] = gather_async.to_s
      params["_ansible_check_mode"] = @check_mode.to_s
      params["_verbosity"] = @verbosity.to_s
      # What real's ssh session reports about itself, which the facts plugin
      # has to present because a role reads it out of `ansible_env` (issue
      # #2302): real's shell command leaves the module interpreter in `_`,
      # and a non-pipelined module exec runs under the `ssh -tt` pty whose
      # device sshd exports as SSH_TTY (pipelining sends the payload over
      # stdin and allocates no tty, so real's session has none either).
      # A local target presents neither, which is why the marker only rides
      # a remote gather. An explicit setup:/gather_facts: task marks its own
      # payload the same way (execute_task_once / execute_batch_group).
      if remote
        FactsGatherer.add_ssh_session_markers(params, SSHUnreachableMsg.pipelining_enabled?(vars_context))
      end
      # Ansible's setup module runs under the host's configured
      # ansible_python_interpreter (host vars or role defaults, which
      # Ansible applies at implicit-gather time) and fails Gathering
      # Facts with rc 127 when it is missing on the target - the facts
      # plugin performs that check there.
      if interpreter = effective_python_interpreter(host, vars_context)
        params["ansible_python_interpreter"] = interpreter
      end

      config = {
        "host" => {
          "name" => host.name,
          "user" => host.user,
          "port" => host.port,
        },
        # gather_subset: is forwarded as a comma-separated list; the
        # facts plugin decides which families to skip.
        "params" => params,
        "vars"   => wire_vars,
      }

      # The implicit setup task is a real task in the play's implicit
      # block, so it inherits the play's become settings and its setup runs
      # under the escalated user (issue #2947).
      begin
        become, become_user, become_flags, become_method = gather_become_settings(host, vars_context)
      rescue e : ConnectionKeywordError
        @facts_connection_keyword_failures[host.name] = e
        return {false, e.message, false}
      end
      if become_method && !become_method.empty? && !valid_become_method?(become_method)
        return {false, "Task failed: Invalid become method specified, could not find matching plugin: " \
                       "'#{become_method}'. Use `ansible-doc -t become -l` to list available plugins.", false}
      end
      if become && become_user && !PluginManager.valid_become_user?(become_user)
        return {false, "become_user #{become_user.inspect} is not a valid username", false}
      end
      result = PluginManager.execute_plugin("facts", Krikri.unquote_key_marker_json(config.to_json), host, vars_context, become, become_user,
        become_flags: become_flags, context_first: true, become_method: become_method)

      # The ssh transport's connection-level failure result carries ONLY the
      # unreachable flag (no "failed" key - it mirrors the shape real's own
      # fatal UNREACHABLE line prints). Gate on it too: a gather whose
      # dispatch never reached the target must book UNREACHABLE, not fall
      # through to the success path below and print `ok:` with no facts
      # while the play carries on (issue #887 - a role default
      # ansible_ssh_user the host rejects).
      if Krikri.result_failed_flag(result) || result["unreachable"]?.try(&.as_bool?) == true
        # The gather_facts action's failed_modules wrapper result (issue
        # #3117): kept whole for the report's own chain + fatal render.
        if result["failed_modules"]?
          @facts_module_failure_results[host.name] = result
        end
        msg = TaskExecutor.facts_failure_message(result)
        # The gatherer marks an rc-127 interpreter-not-found failure with
        # the configured path itself - remember it (and whether this ran
        # over SSH, which decides which shell-error form ansible shows,
        # and whether the target's /bin/sh is dash, which decides that
        # form's wording) so the report below can print the real fatal
        # block.
        if (interp = result["interpreter_missing"]?.try(&.as_s?)) && !interp.empty?
          dash = result["shell_dash"]?.try(&.as_bool?) == true
          @facts_interpreter_missing[host.name] = {interp, remote, dash}
        end
        return {false, msg, result["unreachable"]?.try(&.as_bool?) == true}
      end

      if ansible_facts = result["ansible_facts"]?
        # The gatherer's discovery warnings ride the result under an
        # internal marker - real's are controller-side Display warnings,
        # never result keys, printed on stderr while the first module
        # executes. Emit them here (the implicit gather's own display
        # point). The marker STAYS on the stored result until the report
        # below: the result's own bare `warnings` copy of the same note is
        # skipped only while the marker names it (see
        # ResultDisplay.emit_result_warnings), and the report strips the
        # marker before anything displays the result whole.
        result["_ansible_discovery_warning"]?.try(&.as_a?).try &.each do |warning|
          ResultDisplay.emit_display_warning(warning.as_s? || warning.to_s)
        end
        @facts_results[host.name] = result
        # A later successful gather clears any stale interpreter-failure
        # stamp, so the report below never prints for a host whose facts
        # eventually came through.
        @facts_interpreter_missing.delete(host.name)
        @facts_connection_keyword_failures.delete(host.name)
        @facts_modules_missing.delete(host.name)
        facts = Hash(String, JSON::Any).new
        ansible_facts.as_h.each { |key, value| facts[key] = value }
        # The gather_facts action's own marker (see its comment above),
        # so a persisted cache entry - of either backend - tells a later
        # run of either engine that this host's facts are gathered.
        facts[FACTS_GATHERED_MARKER] = JSON::Any.new(true)
        # Merge, not replace: with the run-scoped fact store this host may
        # already carry facts/set_facts from earlier plays of this run, and
        # Ansible's own re-gather merges the fresh discovery OVER the
        # existing fact cache (set_facts and earlier gathered facts
        # survive; verified against ansible-core 2.19.11). Under the old
        # per-play store the incoming hash started empty, so replace and
        # merge were indistinguishable there.
        @facts[host.name] ||= {} of String => JSON::Any
        facts.each { |key, value| @facts[host.name][key] = value }
        @facts_dict_cache.delete(host.name)
        @hv_generation += 1
        # Ansible persists every gather into the configured cache plugin,
        # not just the ones `smart` could later skip - a run with the
        # default implicit gathering still leaves the next run a warm
        # cache (live-verified vs 2.21.6). It also MERGES a re-gather
        # into whatever the entry already held (VariableManager's
        # set_host_facts does `host_cache |= facts`), so a gather_subset
        # run grows the cache rather than shrinking it.
        persisted = Hash(String, JSON::Any).new
        # The RAW entry, so a value real wrote with a load-bearing tag (a
        # cacheable set_fact's Origin, a top-level fact's Deprecated) keeps
        # it across the re-gather; #read's decoded value could not restore
        # one.
        if cached = FactCache.read_raw(host.name)
          cached.each { |key, value| persisted[key] = value }
        end
        facts.each { |key, value| persisted[key] = value }
        # `ansible_python_interpreter` is a flat connection var Ansible
        # resolves per run, never a cached fact - and a warm entry that
        # carries it makes every later ansible run that seeds from the cache
        # warn "Removed restricted key from module data:
        # ansible_python_interpreter" (clean_facts strips
        # `ansible_.*_interpreter`). The live capture of 2.21.6's own cache
        # has no such key.
        persisted.delete("ansible_python_interpreter")
        FactCache.write(host.name, persisted)
      end

      {true, nil, false}
    rescue ex
      {false, ex.message, false}
    end

    # Whether *host* has gathered facts this run - ansible-core's
    # `_facts_gathered_for_host` (vars/manager.py), which reads
    # `facts.get('_ansible_facts_gathered', False)` off the host's fact
    # cache entry and gates `--gathering smart` on exactly that. So the
    # marker, not "any fact exists", is the question:
    #
    #   * an in-run implicit gather (or an earlier play's) writes the
    #     marker into @facts, so a later play skips, cache or no cache;
    #   * a warm cache entry written by ansible-playbook carries it, so
    #     that host is skipped;
    #   * a set_fact alone, or an explicit `setup:` task, does NOT set it
    #     (the gather action does, a bare setup module result does not),
    #     so the next play under smart gathers - live-verified against
    #     ansible-core 2.21.6 with no cache configured: play 1 `setup:`,
    #     then play 2's implicit gather under `gathering: smart`, still
    #     runs there.
    private def gathered_facts_for?(host : Host) : Bool
      facts = @facts[host.name]?
      return false unless facts
      # A `set_fact: _ansible_facts_gathered: true` lands in @facts at the
      # high tier but never enters ansible's fact cache, which is all
      # `_facts_gathered_for_host` reads - so it must not satisfy the gate.
      return false if @set_facts[host.name]?.try(&.has_key?(FACTS_GATHERED_MARKER))
      facts[FACTS_GATHERED_MARKER]?.try(&.as_bool?) == true
    end

    # Ansible's setup result carries `discovered_interpreter_python`
    # (the interpreter its own discovery resolved) exactly ONCE per host
    # per run - the first module invocation where discovery runs, and it
    # is exempt from the module's own filter (podman-diff setup case W1:
    # Ansible returns ansible_facts = {discovered_interpreter_python} for a
    # filter matching nothing); later invocations find the discovery
    # already cached and never re-emit it (real W2+). This engine's
    # gatherer has no per-host state, so the executor computes the
    # first-gather gate here and threads it to the plugin under
    # _first_gather (see build_plugin_config): a W1-style filtered merge
    # stores the stamp alone, which must count as "already discovered"
    # for the next invocation's gate.
    private def first_gather_for_host?(host : Host) : Bool
      store = @facts[host.name]?
      store.nil? || (store["ansible_python"]?.nil? && store["discovered_interpreter_python"]?.nil?)
    end

    # Real stamps `ansible_facts.discovered_interpreter_python` and the
    # discovery warning onto the FIRST module result per connection
    # (issue #2680): the fact lands on the result only when the task was
    # not delegated, or carried `delegate_facts: true`, while the warning
    # rides every decorated result - a delegated-without-facts result
    # keeps the warning but no fact, and the fact is then stored only on
    # whichever store the fact_host rule names. Setup/gather_facts tasks
    # already carry both from the gatherer, so they are left untouched.
    private def stamp_interpreter_discovery(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any), result : JSON::Any, async_wrapped : Bool = false) : JSON::Any
      return result unless interpreter_discovery_applies?(task, vars_context)
      # Discovery only happens once a module actually reaches the target.
      # A connection-level failure (PluginManager's `_connection_failure`
      # marker - a become failure, a crashed plugin binary), an
      # unspawnable `ansible_ssh_executable` (its own
      # `_ansible_no_module_executed` marker) or an unreachable host never
      # ran a module, and real stamps NEITHER the fact nor the warning
      # there (live-verified vs 2.21.6, issue #2689: a bad ssh executable
      # fails the task with no discovery output, where krikri stamped the
      # controller's own python).
      if hash = result.as_h?
        return result if hash["_connection_failure"]?.try(&.as_bool?) == true
        return result if hash["_ansible_no_module_executed"]?.try(&.as_bool?) == true
        return result if hash["unreachable"]?.try(&.as_bool?) == true
      end
      # A polled async result is the async_status action's own dict, not
      # the module's: real keeps the warning there but never nests the
      # fact in it, while the fact still reaches the host's fact store
      # (live-verified vs 2.21.6).
      stamp_fact = !task.delegate_to || task.delegate_facts?
      # An action plugin that fails before running a backend module (the
      # dnf/yum backend-resolution path) still discovers the interpreter
      # through its own internal gather, so real keeps the warning - but
      # the task's ansible_facts hold only the action's own keys
      # (live-verified vs 2.21.6, issue #2689: a `pkg_mgr: apt` dnf fatal
      # carries the warning yet no `discovered_interpreter_python`).
      if result.as_h?.try(&.["_ansible_action_level"]?.try(&.as_bool?)) == true
        stamp_fact = false
      end
      # A module response the controller refuses while deserializing
      # (strict UTF-8 check) never reaches the action's fact stamping in
      # real, so only the discovery warning rides that failure result.
      if detail = result.as_h?.try(&.["_ansible_error_detail"]?.try(&.as_s?))
        stamp_fact = false if detail.starts_with?("Refusing to deserialize an invalid UTF8 string value: ")
      end
      # Ansible stores a task's facts only on a clean result - its
      # strategy's register_host_variables walk sits in the success
      # branch - so a failed, skipped or unreachable module run must
      # leave interpreter discovery PENDING: the next module task on the
      # connection probes and stamps it again (live-verified vs 2.21.6,
      # issue #2684: with two failing `command:` tasks both results carry
      # the fact and warning real stamps). The fact still rides the
      # result itself, exactly as real nests it under a failed module
      # result; only the fact-store write and the done flag wait for a
      # clean result.
      persist = !facts_discarded?(result) && !async_wrapped
      stamp = next_interpreter_discovery_stamp(task, host, exec_host, vars_context, stamp_fact, persist)
      return result unless stamp
      facts_result, warnings, display_warnings = stamp
      hash = result.as_h?.try(&.dup) || return result
      # Marks the commit for run_until_retries, which has to undo it when
      # this attempt is retried (see discard_retried_interpreter_discovery).
      # Ansible's `_ansible_*` keys never reach register or the console, and
      # both paths strip them by prefix.
      hash["_ansible_discovery_committed"] = JSON::Any.new(true) if persist && stamp_fact
      if stamp_fact
        # The fact host is the delegate under delegate_facts, the origin
        # otherwise - the same store merge_ansible_facts will write to.
        fact_host = (task.delegate_facts? && task.delegate_to) ? exec_host : host
        if persist
          store = (@facts[fact_host.name] ||= {} of String => JSON::Any)
          store["discovered_interpreter_python"] = JSON::Any.new(facts_result)
        end
        unless async_wrapped
          existing = hash["ansible_facts"]?.try(&.as_h?)
          merged = (existing ? existing.dup : Hash(String, JSON::Any).new)
          merged["discovered_interpreter_python"] = JSON::Any.new(facts_result)
          hash["ansible_facts"] = JSON::Any.new(merged)
        end
      end
      existing_warnings = hash["warnings"]?.try(&.as_a?).try(&.to_a) || [] of JSON::Any
      texts = existing_warnings.map { |entry| entry.as_s? || entry.to_s }
      prepended = [] of JSON::Any
      warnings.each do |warning|
        next if texts.includes?(warning)
        texts << warning
        prepended << JSON::Any.new(warning)
      end
      unless prepended.empty? && existing_warnings.empty?
        hash["warnings"] = JSON::Any.new(prepended + existing_warnings)
      end
      hash["_ansible_discovery_warning"] = JSON.parse(display_warnings.to_json) unless display_warnings.empty?
      stamped = JSON::Any.new(hash)
      @hv_generation += 1 if hash.has_key?("ansible_facts") || (stamp_fact && async_wrapped)
      stamped
    end

    # Undoes an attempt's discovery commit when run_until_retries is about
    # to run another attempt. Real's strategy applies only the FINAL
    # attempt's pending facts (plugins/strategy/__init__.py walks
    # register_host_variables for the result it received, and every retry
    # replaces the attempt that produced the previous one), so a retried
    # task's discovery never reaches the host fact store - the next module
    # contact discovers and stamps it again (live-verified vs 2.21.6:
    # `command: /bin/true` with `until: false`, retries: 2 followed by a
    # failing `command:` carries the interpreter fact and its warning on
    # that later result too, issue #2700). The fact stays on this
    # attempt's own result, which the retry discards, and the task vars'
    # `ansible_facts` keep it for the retry's interpreter resolution.
    private def discard_retried_interpreter_discovery(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any), result : JSON::Any) : Nil
      return unless result.as_h?.try(&.["_ansible_discovery_committed"]?).try(&.as_bool?) == true
      fact_host = (task.delegate_facts? && task.delegate_to) ? exec_host : host
      @facts[fact_host.name]?.try &.delete("discovered_interpreter_python")
      @facts_dict_cache.delete(fact_host.name)
      @hv_generation += 1
      if key = interpreter_discovery_key(host, exec_host, vars_context)
        @interpreter_discovery_done.delete(key)
      end
    end

    # Defers the interpreter-discovery stamp of a batched member's
    # controller-side module-argspec violation (see prepare_batch_step's
    # module-validation hook): real validates a module's arguments INSIDE
    # the module binary, i.e. after this connection's discovery, so the
    # violation carries the same first-module stamp every other module
    # failure does - but batch-build computes the violation BEFORE the
    # group's earlier members have run, so a stamp decision taken at build
    # time would fire even when an earlier clean member has already
    # persisted discovery (where real prints the plain shape), and would
    # miss one whose earlier member's failure left discovery pending. The
    # marker rides the result to the group's ordered result phase
    # (execute_batch_group / execute_looped_task_batched), which applies
    # the stamp in task position via #apply_deferred_discovery_stamp. It is
    # `_ansible_`-prefixed like every controller-internal result key, so a
    # result that somehow skips the deferred stamp still never leaks the
    # marker into register: or the console (both strip by prefix).
    private def defer_interpreter_discovery_stamp(result : JSON::Any) : JSON::Any
      hash = result.as_h?.try(&.dup) || return result
      hash["_ansible_deferred_discovery_stamp"] = JSON::Any.new(true)
      JSON::Any.new(hash)
    end

    # Whether *result* carries #defer_interpreter_discovery_stamp's marker:
    # the batched result phases' ordered walk stamps exactly these, in task
    # position, and leaves every other controller-side build result alone.
    private def deferred_discovery_stamp?(result : JSON::Any) : Bool
      result.as_h?.try(&.["_ansible_deferred_discovery_stamp"]?.try(&.as_bool?)) == true
    end

    # The deferred half of #defer_interpreter_discovery_stamp: clears the
    # marker and applies the stamp the batched call site could not decide
    # yet, through #stamp_interpreter_discovery itself - so the stamp-once /
    # failure-doesn't-persist semantics (#2684) are exactly the ones a
    # dispatched module result gets. Returns the result untouched when it
    # carries no marker.
    private def apply_deferred_discovery_stamp(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any), result : JSON::Any) : JSON::Any
      hash = result.as_h?.try(&.dup) || return result
      return result unless hash.delete("_ansible_deferred_discovery_stamp")
      stamp_interpreter_discovery(task, host, exec_host, vars_context, JSON::Any.new(hash))
    end

    private def interpreter_discovery_applies?(task : Task, vars_context : Hash(String, JSON::Any)) : Bool
      name = (task.action_name || task.module_name).split(".").last
      return false if name.in?("raw", "script", "setup", "gather_facts", "debug", "assert", "fail", "pause", "set_fact", "set_stats", "group_by", "add_host", "reboot")
      return false if ActionPluginManager.skips_module_dispatch?(task.module_name)
      return false if PluginManager.controller_only?(task.module_name)
      # A module this engine has no plugin for but whose source it runs
      # anyway - a playbook's/role's `library/<name>.py` through the
      # PythonModuleRunner, or the import gate standing in for an unported
      # collection module - is still a REAL module run on the target, and
      # real resolves its interpreter exactly like a builtin module's: the
      # result carries `ansible_facts.discovered_interpreter_python` and
      # the discovery warning (live-verified vs 2.21.6, issue #2703: a
      # library module task registers
      # `changed, failed, warnings, ansible_facts, msg`, where krikri had
      # neither the fact nor the warning). The unavailable-module SKIP
      # path returns before any stamp, so a module krikri never executes
      # still gets neither.
      return false if FACTS_MODULE_NAMES.includes?(task.module_name.split(".").last)
      return false if action_plugin_source_for(task)
      true
    rescue
      false
    end

    private def discovered_stored_for?(host_name : String) : Bool
      store = @facts[host_name]?
      return true if store.try(&.has_key?("discovered_interpreter_python"))
      @set_facts[host_name]?.try(&.has_key?("discovered_interpreter_python")) == true
    end

    private def next_interpreter_discovery_stamp(task : Task, host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any), stamp_fact : Bool, persist : Bool) : {String, Array(String), Array(String)}?
      # The store this task's fact will land in is the gate: a delegated
      # task without delegate_facts stamps nothing anywhere real caches
      # from, so the next contact on that connection discovers again.
      fact_host_name = (task.delegate_facts? && task.delegate_to) ? exec_host.name : host.name
      # Real resolves a module's interpreter from the TASK VARS' own
      # `ansible_facts` namespace: module_common's _get_shebang raises
      # InterpreterDiscoveryRequiredError only when
      # `discovered_interpreter_python` is absent there. An attempt loop
      # merges each attempt's facts into those vars (task_executor.py's
      # update_task_vars) and recreates the action handler for the retry,
      # so the later attempts of an until:/retries: task run under the
      # interpreter the FIRST attempt discovered and never discover, stamp
      # or carry the fact again (live-verified vs 2.21.6, issue #2700: the
      # exhausted retry's registered result has no ansible_facts while a
      # plain failure keeps it). The task vars describe the PLAYED host, so
      # this only speaks for a fact destined for that host's own store; the
      # store itself stays untouched, leaving discovery pending for the
      # next module contact.
      if fact_host_name == host.name && vars_context["ansible_facts"]?.try(&.["discovered_interpreter_python"]?)
        return nil
      end
      return nil if discovered_stored_for?(fact_host_name)
      key = interpreter_discovery_key(host, exec_host, vars_context) || return nil
      return nil if @interpreter_discovery_done.includes?(key)
      raw = vars_context["ansible_python_interpreter"]?
      configured = nil
      if raw
        begin
          configured = render_task_var_value(raw, vars_context, host.name).as_s?
        rescue
          return nil
        end
      end
      return nil if configured && !configured.empty? && !configured.starts_with?("auto")
      silent = configured.try(&.ends_with?("auto_silent")) == true
      interpreter, found_any = FactsGatherer.discover_python_interpreter
      warnings, display_warnings = FactsGatherer.discovery_warning_messages(host.name, interpreter, found_any, silent)
      @interpreter_discovery_done << key if stamp_fact && persist
      record_discovery_in_loop_task_vars(task, interpreter) if stamp_fact
      {interpreter, warnings, display_warnings}
    end

    # The loop-pass half of real's shared-task_vars discovery write
    # (action/__init__.py's `_configure_module`:
    # `task_vars['ansible_facts'][discovered_key] = self._discovered_interpreter`).
    # Real's worker shares ONE task_vars dict across a loop's items - 2.21's
    # TaskContext.start_loop shallow-copies _base_task_vars per item ("isolate
    # changes to task vars between loop items": top-level keys isolate, the
    # nested `ansible_facts` dict stays shared) - so the first item's
    # discovery satisfies every later item's _get_shebang gate and ONLY that
    # item's result carries the fact (live-verified vs 2.21.6: `command:
    # /nonexistent/x` over `loop: [a, b]` stamps item a and prints item b
    # plain; a looped module-argspec rejection behaves the same). Krikri
    # computed each item's stamp against a context that never saw the earlier
    # items' write - and a failure's non-persisting discovery (#2684) kept
    # the done-flag from ever setting - so every item re-stamped.
    #
    # Only a NON-delegated run gets the write: real's gate reads the
    # delegated vars namespace for a delegated run
    # (`_configure_module`'s `use_vars = task_vars['ansible_delegated_vars']
    # [delegate_to]`), which `get_delegated_vars_and_hostname` rebuilds per
    # loop item - so a delegated item never rides an earlier item's discovery
    # and EVERY delegated item re-discovers (live-verified vs 2.21.6: a
    # `delegate_to:`/`delegate_facts: true` loop stamps its fact on both
    # items). Written ONLY into the running loop pass's own shared namespace
    # (@loop_task_vars_facts, see #begin_loop_task_vars_facts): a plain
    # task's vars_context aliases #facts_dict_for's per-host dict, and a
    # FAILED task's discovery must never persist into that (it would silence
    # the re-stamp of the next task, where real re-discovers - #2684).
    private def record_discovery_in_loop_task_vars(task : Task, interpreter : String) : Nil
      return if task.delegate_to
      return unless shared = @loop_task_vars_facts
      return unless shared[0].same?(task)
      shared[1]["discovered_interpreter_python"] = JSON::Any.new(interpreter)
    end

    # Registers one loop pass's shared task-vars `ansible_facts` namespace -
    # a COPY of the base context's facts dict (never #facts_dict_for's cached
    # per-host dict, whose in-place mutation would persist across tasks) that
    # every item's vars_context then references by that same entry. The copy
    # is what makes the stamp-once write (#record_discovery_in_loop_task_vars)
    # and the _get_shebang-shaped gate above see each other across items while
    # keeping the per-host dict clean. Returns the previous registration for
    # #end_loop_task_vars_facts to restore - a loop pass can nest (a looped
    # include_tasks: whose items run included tasks, themselves looped).
    private def begin_loop_task_vars_facts(task : Task, base_vars_context : Hash(String, JSON::Any)) : {Hash(String, JSON::Any), {Task, Hash(String, JSON::Any)}?}
      previous = @loop_task_vars_facts
      facts = (base_vars_context["ansible_facts"]?.try(&.as_h?) || Hash(String, JSON::Any).new).dup
      @loop_task_vars_facts = {task, facts}
      {facts, previous}
    end

    private def end_loop_task_vars_facts(previous : {Task, Hash(String, JSON::Any)}?) : Nil
      @loop_task_vars_facts = previous
    end

    private def interpreter_discovery_key(host : Host, exec_host : Host, vars_context : Hash(String, JSON::Any)) : String?
      if exec_host != host
        delegate_name = exec_host.name
        delegate = literal_delegate_host(delegate_name)
        stem = delegate_name
        if delegate
          %w[ansible_host ansible_ssh_host ansible_port ansible_ssh_port ansible_user ansible_ssh_user ansible_connection].each do |key|
            stem = "#{stem}|#{key}=#{delegate.vars[key]?.try(&.to_json) || "-"}"
          end
        end
        "delegate:#{stem}"
      else
        # Discovery is cached per inventory host, not per connection: real
        # reads and writes `task_vars['ansible_facts']`, which each host owns
        # separately, so two hosts on one kind of connection each discover
        # (and warn) on their own first module contact. Keying the local/ssh
        # connection alone made every additional host skip discovery - one
        # warning whose host depended on scheduling - where real warns once
        # per host (issue #2699, live-verified vs 2.21.6).
        connection = (vars_context["ansible_connection"]?.try(&.as_s?) || "smart").downcase
        if PluginManager.local_connection?(exec_host, vars_context)
          "local:#{host.name}"
        elsif connection == "local"
          "local:#{host.name}"
        else
          conn = ConnectionSettings.resolve(host, vars_context)
          "ssh:#{conn.conn_host}|#{conn.port}|#{conn.user}|#{host.name}"
        end
      end
    rescue
      nil
    end

    # Show execution recap
    private def merge_ansible_facts(host : Host, result : JSON::Any, high_precedence : Bool = false, task : Task? = nil) : Nil
      # Real applies a task's ansible_facts (and its set_fact value) only
      # when the result is neither failed, unreachable nor skipped: the
      # strategy's `register_host_variables` walk sits in the success branch
      # of `_process_pending_results` (plugins/strategy/__init__.py), so a
      # module that returns facts AND fails shows them in its result but
      # never stores them - live-verified vs 2.21.6 with
      # `setup: {gather_subset: [min]}` + `failed_when: true` (a later
      # `ansible_facts.distribution is defined` answers False) and with
      # `set_fact:` + `failed_when: true`. krikri merged them, so a failing
      # gather left its `discovered_interpreter_python` behind and the next
      # gather skipped the discovery real would run again (issue #2551).
      #
      # Ansible's gather_facts ACTION stamps `_ansible_facts_gathered` onto
      # its own result BEFORE that success-only merge (its run() sets it
      # unconditionally, after the failed/skipped wrappers are built), so a
      # failed or skipped gather's registered result carries the marker
      # exactly like a successful one (live-verified vs 2.21.6: an all-
      # skipped FACTS_MODULES gather still registers it). Written into the
      # shared result hash so a `register:`ed result carries it too.
      if !high_precedence && task && task.module_name.split(".").last == "gather_facts"
        if marked_facts = result["ansible_facts"]?.try(&.as_h?)
          marked_facts[FACTS_GATHERED_MARKER] = JSON::Any.new(true)
        end
      end
      return if facts_discarded?(result)
      # `debug` and `include_vars` register an EMPTY cacheable-fact layer
      # (their action plugins do, so their own `ansible_facts` never reach
      # the fact cache), and a plain set_fact registers one to keep its
      # value out of it. Real's strategy still applies that layer, and
      # set_host_facts re-writes the host's entry for it - an empty
      # `{"__payload__": "{}"}` one where there was none, the seeded facts
      # re-written unchanged otherwise (issue #2840, live-verified vs
      # 2.21.6). Actions returning no facts register NO layer, so a
      # `command:`/`assert:`/... result leaves the cache untouched.
      write_empty_cacheable_fact_layer(host, task) if registers_empty_cacheable_fact_layer?(result, task)
      return unless ansible_facts = result["ansible_facts"]?
      return unless facts_hash = ansible_facts.as_h?

      # host here can be a `delegate_to:` + `delegate_facts: true` target
      # (xe0nic.ansible_vprotect_server's own `delegate_to: localhost` /
      # `delegate_facts: true` idiom for stashing a computed FQDN onto
      # "localhost") rather than one of the play's own hosts - those only
      # get pre-seeded into @facts/@set_facts for the play's ACTUAL hosts
      # (executor.cr's own per-host init loop), so an arbitrary delegate
      # target crashed the whole process with "Missing hash key" the
      # first time anything delegated a fact to it.
      @facts[host.name] ||= {} of String => JSON::Any
      @set_facts[host.name] ||= {} of String => JSON::Any
      @set_fact_origins[host.name] ||= {} of String => VarOrigin

      # WHY: real's TaskExecutor splits its fact merge by action
      # (task_executor.py's _ACTION_WITH_CLEAN_FACTS): a set_fact/include_vars
      # result only updates the task VARS, which is why
      # `ansible_facts.<name> is defined` stays false for a plain set_fact,
      # while a module's own facts go through namespace_facts into the
      # `ansible_facts` dict. A `cacheable: yes` set_fact is the exception -
      # set_fact's action plugin marks its result `_ansible_facts_cacheable`
      # and TaskExecutor writes those keys through set_host_facts, i.e. into
      # the FACT CACHE, which IS what `ansible_facts.*` reads
      # (live-verified vs 2.21.6 in all three shapes). Publishing every
      # high-precedence key here made amtega.packages' own
      # `ansible_facts._packages_python_process_required | default(true)`
      # read the `false` its earlier set_fact had just stored where real
      # reads the `true` default, so its dnf loop came out empty and the
      # task skipped where real installed python3-virtualenv and failed
      # (issue #2466).
      cacheable_facts = high_precedence && result["_ansible_facts_cacheable"]?.try(&.as_bool?) == true

      # One id for the whole result: every value it stores shares a tag.
      tag_write = VarSubstitutor.next_tagged_value_write

      facts_hash.each do |key, value|
        @facts[host.name][key] = value if !high_precedence || cacheable_facts
        if high_precedence
          @set_facts[host.name][key] = value
          # set_fact's own result is applied here (real's
          # vars/manager.py set_host_facts), which is where real warns -
          # before that task's ok: line - for a reserved-name key; the
          # merge only runs for an applied result, so a skipped task
          # stays silent like real's skipped-task path.
          warn_reserved_set_fact_key(task, key) if task
          # The value token's position in the set_fact task's own source
          # file - real's data lineage for a set_fact-sourced value
          # points there (unlike a gathered fact or registered result,
          # which get the conditional's own token). A key the scan cannot
          # locate simply gets no origin.
          if task && (origin = set_fact_value_origin(task, key))
            @set_fact_origins[host.name][key] = origin
          end
        end
        # Write-time unsafe marking (the per-task context build marks these
        # stores too, but a host that never executes again would otherwise
        # never get its write marked - see VarSubstitutor.
        # add_resolved_var_name's comment). Value-level for every fact;
        # the NAME-level registry addition is for high-precedence set_fact
        # keys only, which the context build registers unconditionally -
        # a bare fact key must not gate an author var that happens to
        # share its name.
        UnsafeValues.mark_value(value)
        VarSubstitutor.add_resolved_var_name(host.name, key) if high_precedence
        # A set_fact: write also records the name's own value PROVENANCE:
        # real stores whatever object the value template produced, so a
        # bare fact copy keeps the injected deprecation tag and warns on
        # every later read while a freshly built value does not (see
        # VarSubstitutor.set_fact_fact_tagged_value?).
        if high_precedence
          VarSubstitutor.add_set_fact_var_name(host.name, key)
          VarSubstitutor.record_tagged_value_write(host.name, key, tag_write)
          if (value_text = task.try(&.params[key]?))
            VarSubstitutor.set_set_fact_value_text(host.name, key, value_text)
          else
            VarSubstitutor.clear_set_fact_value_text(host.name, key)
          end
        end
      end
      @facts_dict_cache.delete(host.name)
      @hv_generation += 1
      # Real's strategy applies every result's CACHEABLE_FACT layer through
      # VariableManager.set_host_facts, so the configured cache gets the
      # facts even when no gather ever runs - an explicit `setup:` task, a
      # `package_facts:` result and a `cacheable: yes` set_fact all leave
      # an entry (issue #2841, live-verified vs 2.21.6). The values keep
      # the tags the layer's objects carry: a set_fact's values are the
      # templated objects it stored (tagged, with their Origin), a module's
      # `ansible_facts` came from its JSON stdout and have none.
      if cacheable_facts
        apply_fact_cache_layer(host, task, facts_hash, encoded_cacheable_facts(task, host, facts_hash))
      elsif !high_precedence
        apply_fact_cache_layer(host, task, facts_hash, nil)
      end
    end

    # Whether this result's facts belong to the host at all (see
    # #merge_ansible_facts): a failed, unreachable or skipped task's facts
    # never do. `failed` is read AFTER changed_when:/failed_when:, the
    # verdict real's strategy branches on.
    private def facts_discarded?(result : JSON::Any) : Bool
      return true if Krikri.result_failed_flag(result)
      return true if result["skipped"]?.try(&.as_bool?) == true
      result["unreachable"]?.try(&.as_bool?) == true
    end

    # Whether *task*'s action plugin registers an empty cacheable-fact
    # layer instead of the facts in *result* (see the call site in
    # merge_ansible_facts). `debug` always does; `set_fact` does for a
    # non-cacheable write, while a `cacheable: yes` one registers its own
    # facts, which are applied as their tagged serialization (issue
    # #2841). include_vars registers the empty layer too, but books its
    # result outside merge_ansible_facts (its success paths call the
    # writer directly).
    private def registers_empty_cacheable_fact_layer?(result : JSON::Any, task : Task?) : Bool
      return false unless task
      case task.module_name.split('.').last
      when "debug"    then true
      when "set_fact" then result["_ansible_facts_cacheable"]?.try(&.as_bool?) != true
      else                 false
      end
    end

    # Applies the empty cacheable-fact layer described at its call site -
    # include_vars books its own result without going through
    # merge_ansible_facts, so its success paths call this directly.
    private def write_empty_cacheable_fact_layer(host : Host, task : Task? = nil) : Nil
      apply_fact_cache_layer(host, task, {} of String => JSON::Any, nil)
    end

    # Writes one applied result's cacheable-fact layer for every host the
    # layer belongs to. Real's strategy fans a `run_once:` task's pending
    # layers out over `get_task_hosts`, which IS the whole play for such a
    # task, so one `run_once:` `debug:`/`include_vars:`/`set_fact:` leaves
    # an entry for every play host - not only the one that executed
    # (issue #2841, live-verified vs 2.21.6 with a two-host play). A
    # `delegate_facts: true` result is the one exception: real substitutes
    # the DELEGATE for the host list, run_once or not.
    private def apply_fact_cache_layer(host : Host, task : Task?, facts : Hash(String, JSON::Any), encoded : Hash(String, JSON::Any)?) : Nil
      return unless FactCache.enabled?
      cache_layer_hosts(task, host).each do |target|
        FactCache.apply_layer(target.name, facts, encoded)
      end
    end

    private def cache_layer_hosts(task : Task?, host : Host) : Array(Host)
      return [host] unless task
      return [host] if task.delegate_facts? && task.delegate_to
      return [host] unless task.run_once?
      # `_hosts_cache` spans the whole play, serial batches included, so a
      # run_once in an early batch still writes a not-yet-run host's entry.
      candidates = @play_hosts || @hosts
      candidates.reject { |candidate| @unreachable_hosts.includes?(candidate.name) }
    end

    # The tagged serialization of a `cacheable: yes` set_fact's values -
    # exactly what real's cache-persistence interposer writes. An empty
    # result means the task has no source position to tag from (an
    # include-created task), in which case the caller writes the plain
    # values; the entry is still persisted either way.
    private def encoded_cacheable_facts(task : Task?, host : Host, facts : Hash(String, JSON::Any)) : Hash(String, JSON::Any)?
      return nil unless task
      file = task.source_file
      return nil unless file && task.source_line > 0 && File.file?(file)
      map = YamlSourceMap.scan(File.read(file))
      task_path = map.path_at?(task.source_line, task.source_col)
      encoded = Hash(String, JSON::Any).new
      facts.each do |key, value|
        origins, trusted = fact_cache_tag_info(task, host, key, value, map, task_path)
        encoded[key] = FactCacheTags.encode(value, origins, trusted)
      end
      encoded
    end

    # The Origins real's tag propagation keeps for one set_fact value.
    #
    # A whole-span `{{ name }}` returns the variable's own object (or the
    # string rebuilt from it), so real keeps that value's OWN defining
    # position - a play/role/task var's value token, a loop item's element
    # in the `loop:` list. Any other template (a filter, a concatenation,
    # a fact read) builds a fresh value, which real retags with the
    # set_fact value token itself. A literal keeps every node's own
    # position - the container's `[`/`{` and each leaf.
    #
    # Verified against ansible-core 2.21.6; tags real adds for a
    # top-level-fact read (`Deprecated`) are a separate mechanism and not
    # reproduced here.
    private def fact_cache_tag_info(task : Task, host : Host, key : String, value : JSON::Any, map : YamlSourceMap, task_path : String?) : {Hash(Array(String), FactCacheTags::Origin), Bool}
      literal_origins = Hash(Array(String), FactCacheTags::Origin).new
      if literal = set_fact_value_origin(task, key)
        if (node_path = map.path_at?(literal.line, literal.column)) && (file = task.source_file)
          add_fact_cache_origin_tree(map, node_path, file, literal_origins)
        end
        literal_origins[[] of String] ||= FactCacheTags::Origin.new(literal.path, literal.line, literal.column)
      end

      text = task.params[key]?
      if text && (expression = bare_template_expression(text))
        if inherited = inherited_fact_cache_origins(task, host, expression, value, map, task_path)
          return {inherited, true}
        end
        # A bare variable with no file origin to inherit (a fact read, a
        # registered result) or any other expression: real retags the fresh
        # value with the set_fact token and leaves it untrusted.
        return {literal_origins, false}
      end
      # A literal is trusted wherever a str leaf is templated as itself. A
      # concatenation (`pre-{{ x }}`) or a block-tag template is not - real
      # drops TrustedAsTemplate for those (live-verified vs 2.21.6).
      trusted = text.nil? || !(text.includes?("{{") || text.includes?("{%") || text.includes?("{#"))
      {literal_origins, trusted}
    end

    # The expression inside a whole-span `{{ ... }}` value text, nil for a
    # literal, a concatenation or a block-tag template.
    private def bare_template_expression(text : String) : String?
      stripped = text.strip
      return nil unless stripped.starts_with?("{{") && stripped.ends_with?("}}")
      inner = VarSubstitutor.whole_span_expression(stripped)
      return nil if inner.includes?("{{") || inner.includes?("}}") || inner.includes?("{#") || inner.includes?("{%")
      inner
    end

    # Origins inherited from the variable a whole-span `{{ name }}` value
    # reads, nil when the expression is not a plain variable access (or
    # the variable has no file position to tag from).
    private def inherited_fact_cache_origins(task : Task, host : Host, expression : String, value : JSON::Any, task_map : YamlSourceMap, task_path : String?) : Hash(Array(String), FactCacheTags::Origin)?
      match = expression.match(/\A([A-Za-z_][A-Za-z0-9_]*)((?:(?:\.[A-Za-z_][A-Za-z0-9_]*)|(?:\[\s*(?:\d+|'[^']*'|"[^"]*")\s*\]))*)\z/)
      return nil unless match
      name = match[1]
      chain = access_chain_segments(match[2])
      if name == (task.loop_var || "item")
        return loop_item_fact_cache_origins(task, value, task_map, task_path)
      end
      origin = var_origin_for(task, host, name, runtime_marker: true)
      return nil unless origin.is_a?(FileVarOrigin)
      return nil unless File.file?(origin.path)
      map = YamlSourceMap.scan(File.read(origin.path))
      node = map.path_at?(origin.line, origin.column)
      return nil unless node
      node = chain.empty? ? node : "#{node}/#{chain.join("/")}"
      origins = Hash(Array(String), FactCacheTags::Origin).new
      add_fact_cache_origin_tree(map, node, origin.path, origins)
      origins.empty? ? nil : origins
    end

    # The `.key`/`['key']`/`[0]` access chain after the variable name, as
    # bare path segments.
    private def access_chain_segments(chain : String) : Array(String)
      segments = [] of String
      rest = chain
      while rest.size > 0
        consumed : Int32? = nil
        if m = rest.match(/\A\.([A-Za-z_][A-Za-z0-9_]*)/)
          segments << m[1]
          consumed = m[0].size
        elsif m = rest.match(/\A\[\s*(\d+|'[^']*'|"[^"]*")\s*\]/)
          inner = m[1]
          inner = inner[1...-1] if inner.starts_with?('\'') || inner.starts_with?('"')
          segments << inner
          consumed = m[0].size
        end
        break unless consumed
        rest = rest[consumed..]
      end
      segments
    end

    # Origins for a `{{ item }}` value read of a literal `loop:`/`with_items:`
    # list: real keeps the ELEMENT's own position in the list (plus each of
    # its nested nodes' positions for a container item). The item is matched
    # by value, which is what the frozen task carries - two identical items
    # share a value and the first position wins.
    private def loop_item_fact_cache_origins(task : Task, value : JSON::Any, map : YamlSourceMap, task_path : String?) : Hash(Array(String), FactCacheTags::Origin)?
      return nil unless task_path
      return nil unless (kind = task.loop_literal_kind)
      items = task.loop_items
      return nil unless items
      index = items.index { |item| item == value }
      return nil unless index
      origins = Hash(Array(String), FactCacheTags::Origin).new
      add_fact_cache_origin_tree(map, "#{task_path}/#{kind}/#{index}", task.source_file || "", origins)
      origins.empty? ? nil : origins
    end

    # Adds *node_path* and every node under it, keyed by the path RELATIVE
    # to it (the empty path for the node itself), so the encoder can tag
    # each nested leaf with its own source position. *file* is the file the
    # map was scanned from - YamlSourceMap itself carries only positions.
    private def add_fact_cache_origin_tree(map : YamlSourceMap, node_path : String, file : String, origins : Hash(Array(String), FactCacheTags::Origin)) : Nil
      map.nodes_under(node_path).each do |path, pos|
        relative = if path == node_path
                     [] of String
                   else
                     path[(node_path.size + 1)..].split('/')
                   end
        origins[relative] = FactCacheTags::Origin.new(File.expand_path(file), pos[0], pos[1])
      end
    end

    # `register:` and `set_fact:` share ONE precedence tier in Ansible (its
    # documented "set_facts / registered vars" level), so within that tier
    # the LAST write wins: a register over a name an earlier set_fact set
    # beats it, and a later set_fact beats the register again (verified
    # against ansible-core 2.21.6 in both orders). Without the shadow clear
    # here the set_fact tier always won - base_context_b_for applies it
    # after every registered var - so RedHatOfficial.rhel9_cis_server_l1's
    # `set_fact: authselect_current_profile: '<profile>'` shadowed its own
    # later `register: authselect_current_profile` of the same name, and
    # `authselect_current_profile.stdout` failed a command task's arg
    # finalization with "object of type 'str' has no attribute 'stdout'"
    # (round 29938266) where real ansible ran the task fine.
    private def store_registered_var(host : Host, name : String, value : JSON::Any) : Nil
      @registered_vars[host.name][name] = value
      @set_facts[host.name]?.try(&.delete(name))
      @set_fact_origins[host.name]?.try(&.delete(name))
      # A fresh write replaces whatever tagged values the previous value
      # carried; the loop register path re-records its own (see
      # VarSubstitutor#record_loop_result_tagged_paths).
      VarSubstitutor.clear_stored_tagged_value_paths(host.name, name)
    end

    # Real (2.19, live-verified) prints, on stderr immediately before the
    # set_fact task's ok: line, the same reserved-name warning the
    # vars:-key path emits - "[WARNING]: Found variable using reserved
    # name '<key>'." plus the key's own Origin block and a blank line -
    # once per key position per run (Display.warning's dedup). The Origin
    # scan is ResultDisplay.mapping_key_origin's; merge_ansible_facts
    # runs inside concurrent per-host fibers, so the dedup set needs the
    # mutex like playbook_parser.cr's @@reserved_toplevel_var_warnings.
    @@reserved_set_fact_warnings = Set(String).new
    RESERVED_SET_FACT_WARN_MUTEX = Mutex.new

    private def warn_reserved_set_fact_key(task : Task, key : String) : Nil
      return unless PlaybookParser::RESERVED_VAR_NAMES.includes?(key)
      return unless origin = ResultDisplay.mapping_key_origin(task, key)
      dedup_key = "#{key}\n#{origin}"
      RESERVED_SET_FACT_WARN_MUTEX.synchronize do
        return if @@reserved_set_fact_warnings.includes?(dedup_key)
        @@reserved_set_fact_warnings << dedup_key
        STDERR.puts "[WARNING]: Found variable using reserved name '#{key}'."
        STDERR.puts origin
        STDERR.puts
      end
    end

    # with_first_found: yields exactly one item - the first candidate path
    # that exists on the *controller* - or none at all when nothing
    # matched. Candidates are templated, so they can only be resolved
    # here, not at parse time.

    # The VALUE token's position for a set_fact mapping key named `key`:
    # the first character after the key's colon, quote included - the
    # position real's data lineage reports for a set_fact-sourced value
    # (live-verified 2.19.11: `user: setfact_value` reports the value's
    # column, not the key's). Same best-effort line scan as
    # ResultDisplay's mapping_key_origin (quoted keys carry their colon
    # after the closing quote; only a whitespace-prefixed mapping key
    # matches), but pointing at the value like task_param_value_origin.
    private def set_fact_value_origin(task : Task, key : String) : FileVarOrigin?
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)

      lines = File.read_lines(path)
      needles = {"\"#{key}\":", "'#{key}':", "#{key}:"}
      ((task.source_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        at = needles.compact_map { |needle| line.index(needle) }.min?
        next unless at
        # only a mapping key: nothing but whitespace before it
        next unless line[0...at].strip.empty?
        col = at + line[at..].index!(':') + 1
        while col < line.size && line[col] == ' '
          col += 1
        end
        if col < line.size && line[col] != '\n'
          return FileVarOrigin.new(File.expand_path(path), idx + 1, col + 1)
        end
        # Folded form (`key:` with the value on the next line): the first
        # non-blank character of that line.
        ((idx + 1)...lines.size).each do |value_idx|
          value_line = lines[value_idx]
          stripped = value_line.lstrip
          next if stripped.empty?
          return FileVarOrigin.new(File.expand_path(path), value_idx + 1, value_line.size - stripped.size + 1)
        end
        return nil
      end
      nil
    end
  end
end
