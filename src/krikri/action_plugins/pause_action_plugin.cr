require "json"
require "../base_action_plugin"

module Krikri
  # pause: (ansible.builtin.pause) as a controller-side action plugin -
  # behavior matched to plugins/pause.cr. Sleeping here blocks this host's own
  # execution fiber via Crystal's cooperative scheduler, the same
  # wall-clock delay a subprocess sleep produced before, but without the
  # subprocess (or, for a remote host, the SSH round trip) that used to
  # carry it out. plugins/pause.cr is kept as a real, working binary for
  # `--async`/manual invocation.
  #
  # krikri has no interactive TTY/prompt model, so it never blocks on
  # stdin - which matches Ansible's own non-interactive behavior
  # (verified against ansible-core 2.21.6: with closed stdin and no
  # duration, real pause warns "Not waiting for response to prompt as
  # stdin is not interactive" and continues immediately, ok). The
  # prompt text is display-only in Ansible: the result's stdout is
  # ALWAYS "Paused for X seconds|minutes" computed from the actual
  # elapsed wall-clock time (rounded to 2 decimals, minutes-unit divided
  # by 60), never the requested amount and never the prompt text.
  #
  # Ansible 2.21.6 semantics behavior matched to the action plugin:
  # - seconds/minutes are `{'type': int}`-validated BEFORE anything
  #   happens: native float values truncate (int(1.5) -> 1), a quoted
  #   non-integer string ("1.5") is rejected by the spec check, and
  #   non-numerics fail the task (failed=True, no wait, no crash).
  # - a computed duration below 1 second is clamped up to 1 (so
  #   `minutes: 0` still waits ~1 second, and its elapsed-based stdout
  #   reads "Paused for 0.02 minutes", not "0.0").
  # - delta is the integer elapsed seconds; never `changed`; runs under
  #   check mode (verified, not assumed).
  # - with a duration, the action plugin WRITES to the console itself
  #   before waiting: "Pausing for <n> seconds" (plus " (output is
  #   hidden)" when echo: false), and - only when a prompt was given -
  #   a second line telling the user how to cut the wait short, which
  #   carries a trailing CR because Ansible prints it as `display(msg + "\r")`
  #   on a TTY it never actually reaches with non-interactive stdin.
  #   A duration expressed in minutes prints the CONVERTED second count
  #   (`minutes: 1` -> "Pausing for 60 seconds"), not the minutes value.
  class PauseActionPlugin < ActionPlugin
    # The warning real's pause raises when there is no duration to wait on
    # and stdin cannot be read. It rides the RESULT (`warnings: [...]`, see
    # execute) instead of being written to stderr here: real's Display
    # deduplicates the same text run-wide, so two prompt-only pauses in one
    # play each register their own `warnings` while the `[WARNING]:` line
    # prints once - and ResultDisplay's result-warning funnel is where
    # krikri already owns that dedupe and its placement ahead of the ok:
    # line (live-verified vs 2.21.6, issue #2657).
    STDIN_WARNING = "Not waiting for response to prompt as stdin is not interactive"

    # The console line real appends to a duration-gated pause so the user
    # knows a TTY-less run is just sleeping (pause.py's seconds branch).
    # Its trailing CR is Ansible's, not ours.
    INTERRUPT_HINT = "(ctrl+C then 'C' = continue early, ctrl+C then 'A' = abort)\r"

    def execute : ActionResult
      parsed = parse_duration
      return parsed if parsed.is_a?(ActionResult)
      wait, unit = parsed

      # echo is read BEFORE real narrows it (`echo = seconds is None and
      # echo`), so it still decides the " (output is hidden)" note on a
      # duration-gated pause. It rides a str type, so the lenient
      # true-spellings all land here, not a native-bool check.
      echo = @params["echo"]? ? Krikri.lenient_boolean_true?(@params["echo"]?) : true
      echo_note = echo ? "" : " (output is hidden)"

      warnings = [] of String
      warnings << STDIN_WARNING unless wait

      start = Time.local
      # Only a duration makes the prompt a "wait for N, interruptible" one.
      # The console lines are handed to ResultDisplay instead of written
      # here: Ansible's action plugin writes them itself, so they always land
      # between the task's own output and this item's status line -
      # including per loop item, where krikri defers every item's display
      # to the end of the loop (executor_loops.cr's finish_looped_task)
      # and writing here would print every item's banner before the very
      # first item's "ok:".
      console_lines, timed_out, credited = pause_console(wait, echo_note)
      stop = Time.local

      # The task's own `timeout:` deadline expired during the wait - real's
      # alarm fires mid-sleep and unwinds the action with the task-timeout
      # failure (live-verified vs 2.21.6: `pause: seconds: 30, timeout: 2`
      # still shows the "Pausing for 30 seconds" line, then the standard
      # [ERROR] block + fatal). The console lines were already built above;
      # they ride the marker result so the executor's conversion keeps
      # them on the timed-out result (see
      # TaskExecutor#action_plugin_timeout_result). The deadline-aware
      # sleep in pause_console ends just BEFORE the executor's own
      # deadline guard expires, so this result always wins that race.
      return deadline_kill_result(console_lines) if timed_out

      elapsed = (stop - start).total_seconds + credited
      shown = unit == "minutes" ? (elapsed / 60).round(2) : elapsed.round(2)

      extra = {
        "start"      => JSON::Any.new(format_time(start)),
        "stop"       => JSON::Any.new(format_time(stop)),
        "delta"      => JSON::Any.new(elapsed.to_i64),
        "stdout"     => JSON::Any.new("Paused for #{shown} #{unit}"),
        "stderr"     => JSON::Any.new(""),
        "rc"         => JSON::Any.new(0_i64),
        "echo"       => JSON::Any.new(echo),
        "user_input" => JSON::Any.new(""),
      }
      # Engine-internal: the console lines never belong in Ansible's pause
      # result dict, and the _ansible_ prefix is what keeps them out of
      # register: and of every LOOPED per-item results[] entry (both
      # strip the prefix).
      extra["_ansible_pause_console"] = JSON::Any.new(console_lines) if console_lines
      # 2.21.6 derives stdout_lines/stderr_lines for EVERY result carrying
      # stdout/stderr (ansible._internal._task.UnifiedTaskResult.
      # as_result_dict), pause included: a registered pause result ends
      # `..., user_input, stdout_lines: ["Paused for N seconds"],
      # stderr_lines: []`. The 2.19-era opt-out this plugin used to carry
      # (`_ansible_omit_command_lines`) suppressed exactly those two keys,
      # one of the registered-shape divergences issue #2657 found
      # (live-verified vs 2.21.6).
      extra["warnings"] = JSON::Any.new(warnings.map { |text| JSON::Any.new(text) }) unless warnings.empty?
      # Ansible 2.21.6's registered pause result order (live-verified via
      # `{{ r | to_json }}`): changed, failed, warnings, rc, stderr, stdout,
      # start, stop, delta, echo, user_input, stdout_lines, stderr_lines.
      # `failed` and `warnings` lead through ResultShape's LEAD_KEYS (which
      # this builder's own key_order does not disturb - unlisted keys keep
      # their built position, so failed stays second and warnings follows
      # it), and the derived *_lines are appended last; msg: "" never
      # serializes.
      ActionResult.final(ActionResult.plugin_result_json(false, false, "", extra,
        key_order: ["changed", "rc", "stderr", "stdout", "start", "stop", "delta", "echo", "user_input"]))
    end

    # seconds/minutes are `{'type': int}`-validated BEFORE anything
    # happens (native floats truncate, quoted non-integer strings and other
    # non-numerics fail the task), and
    # the two are mutually exclusive. Returns the {wait, unit} pair, or
    # the failure ActionResult for the exclusive/invalid cases.
    private def parse_duration : {Int64?, String} | ActionResult
      seconds_param = @params["seconds"]?
      minutes_param = @params["minutes"]?

      if seconds_param && minutes_param
        return ActionResult.final(ActionResult.plugin_result_json(false, true, "parameters are mutually exclusive: minutes|seconds"))
      end

      if seconds_param
        value = parse_int_arg(seconds_param, "seconds")
        return validation_failure("seconds") unless value
        {value, "seconds"}
      elsif minutes_param
        value = parse_int_arg(minutes_param, "minutes")
        return validation_failure("minutes") unless value
        {value * 60, "minutes"}
      else
        {nil, "minutes"}
      end
    end

    # The timed-out pause's marker result: the executor converts it to
    # real's task-timeout failure shape while keeping the console lines
    # (already built - real's pause writes them before the alarm fires).
    private def deadline_kill_result(console_lines : Array(JSON::Any)?) : ActionResult
      lines = console_lines || Array(JSON::Any).new
      ActionResult.final(ActionResult.plugin_result_json(false, true, "",
        {
          "_ansible_pause_console" => JSON::Any.new(lines),
          "_task_timeout"          => JSON::Any.new(0_i64),
        }))
    end

    # A duration pause's console lines (nil when there is no wait at all),
    # doing the sleep itself - and honoring the task's `timeout:`
    # deadline when it is shorter than the wait (the second tuple element
    # reports that expiry, the third credits back the sleep the test scale
    # shrank, so the reported elapsed stays the unscaled duration). Real
    # clamps the CONVERTED second count up to 1
    # before both the console line and the sleep, so `seconds: 0`,
    # `minutes: 0` and any negative all announce and wait the same 1
    # second. The interrupt hint is the PROMPT's slot, not an extra line:
    # with a prompt Ansible prints it after the "Pausing for" line, and with
    # no prompt it REPLACES the prompt instead - which is never written at
    # all with non-interactive stdin.
    # KRIKRI_TEST_SLEEP_SCALE, same contract as AptLockRetry's retry sleep:
    # the suite sets it (e.g. "0.01") so duration pauses don't pay the real
    # wall clock; unset it is 1.0 and this is an exact sleep. Standalone
    # plugins/pause.cr stays unscaled - its own specs assert real elapsed
    # time. The pause_console sleep only shrinks; the console line and the
    # reported elapsed/`Paused for` text stay computed from the UNSCALED
    # duration (the caller credits the difference back).
    private def test_sleep_scale : Float64
      raw = ENV["KRIKRI_TEST_SLEEP_SCALE"]?.try(&.to_f?)
      raw ? raw.clamp(0.0, 1.0) : 1.0
    end

    private def pause_console(wait : Int64?, echo_note : String) : {Array(JSON::Any)?, Bool, Float64}
      return {nil, false, 0.0} unless wait
      clamped = wait < 1 ? 1_i64 : wait
      console = ["Pausing for #{clamped} seconds#{echo_note}"]
      console << INTERRUPT_HINT if prompt_given?
      lines = console.map { |line| JSON::Any.new(line) }
      if (deadline = @deadline) && (left = (deadline - Time.instant).total_seconds) < clamped
        # The `timeout:` deadline is shorter than the wait: sleep only
        # the remaining budget, minus a small margin so this result
        # (which carries the console lines real shows before the
        # [ERROR] block) beats the executor's own deadline guard.
        sleep Math.max(left - 0.1, 0.0).seconds
        return {lines, true, 0.0}
      end
      scale = test_sleep_scale
      sleep (clamped * scale).seconds
      {lines, false, clamped * (1.0 - scale)}
    end

    # Ansible's own `if new_module_args['prompt']` truthiness test on the
    # spec-converted prompt: absent, explicit None and an empty string all
    # take Ansible's default "Press enter to continue" prompt (which then
    # becomes the interrupt hint instead of being printed).
    private def prompt_given? : Bool
      prompt = @params["prompt"]?
      return false if prompt.nil? || prompt == Krikri::NONE_SENTINEL
      Krikri.python_param_truthy?(prompt)
    end

    # Real validates seconds/minutes through the int CALLABLE, so what
    # arrives already passed that check upstream and this only has to
    # recover the VALUE - the Python-truthy cases the demoted wire text
    # alone cannot express: a natively-typed `seconds: true` is 1 and
    # `seconds: false` is 0 (bool IS an int in Python, and both end up
    # clamped to the same 1-second wait), a native float truncates
    # (int(1.9) == 1), and a native int needs no parsing at all. A
    # quoted string that is not int-shaped ("1.5") is rejected by the
    # spec check before this plugin runs, so the float fallback here only
    # ever sees a genuinely integer-shaped value.
    private def parse_int_arg(value : String, name : String) : Int64?
      if native = Krikri.non_string_scalar(value)
        case raw = native.raw
        when Bool    then raw ? 1_i64 : 0_i64
        when Int64   then raw
        when Int32   then raw.to_i64
        when Float64 then raw.to_i64
        end
      else
        s = value.strip
        sign = 1_i64
        if s.starts_with?('-')
          sign = -1_i64
          s = s[1..]
        elsif s.starts_with?('+')
          s = s[1..]
        end
        return nil unless s.matches?(/\A[0-9](?:_?[0-9])*\z/)
        digits = s.delete('_')
        parsed = digits.to_i64?
        return nil unless parsed
        sign * parsed
      end
    end

    private def validation_failure(name : String) : ActionResult
      ActionResult.final(ActionResult.plugin_result_json(false, true, "argument '#{name}' of type int could not be converted to an int"))
    end

    private def format_time(time : Time) : String
      time.to_s("%Y-%m-%d %H:%M:%S.%6N")
    end
  end
end
