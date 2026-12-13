#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"

module Krikri
  # WaitForConnection plugin - matches ansible.builtin.wait_for_connection.
  #
  # Controller-only (see plugin_manager.cr's own CONTROLLER_ONLY_PLUGINS
  # comment for the full story) - this plugin never gets uploaded to and
  # executed ON the target, since that would require the very connection
  # it exists to wait for. Instead it runs here, on the controller, and
  # retries the actual connection attempt itself via #remote_exec
  # (SSHManager for a real remote host, LocalExecutor for
  # ansible_connection=local) - the same thing Ansible's own module
  # does by retrying its connection plugin.
  #
  # delay: seconds to wait before the FIRST attempt (Ansible: give
  # a just-triggered reboot/service-restart a head start before even
  # trying). sleep: seconds between retries. timeout: overall deadline
  # for the retry loop ONLY - Ansible's action plugin sleeps the
  # full delay first and starts the deadline clock afterwards, so a
  # delay: larger than timeout: is applied in full and only then times
  # out (the deadline never absorbs the delay).
  # connect_timeout: bounds each individual attempt's own connection
  # wait, reusing SSHManager#exec's own process-timeout parameter -
  # the Ansible module has this as a distinct, smaller-than-timeout knob
  # specifically so one hung attempt can't eat the whole budget.
  # Check mode short-circuits to skipped before any probe (Ansible's own action plugin does the same), and every result
  # carries elapsed: whole seconds since task start, success or
  # timeout alike - Ansible always sets it too.
  class WaitForConnectionPlugin < BasePlugin
    # 2^31 days in seconds - timedelta's day count normalises through a C
    # int, so anything past this raises CPython's C-conversion
    # OverflowError before the 999999999-day range check. The bound is
    # asymmetric: -2^31 DAYS is still representable as an int (INT_MIN),
    # so the negative side only overflows one second further down.
    TIMEDELTA_C_INT_SECONDS = 185_542_587_187_200_i128
    # timedelta's own maximum: 999_999_999 days plus one day's seconds.
    TIMEDELTA_MAX_SECONDS = 86_399_999_999_999_i128
    # The negative bound is exactly -999_999_999 days in seconds, with
    # no extra day of seconds like the positive side: floor division
    # puts any negative remainder in the day count, so this many
    # seconds still carries days=-999999999 and is valid, and one
    # second further down carries days=-1000000000 and overflows
    # (verified vs CPython).
    TIMEDELTA_MIN_SECONDS = -86_399_999_913_600_i128
    # PyTime_t is int64 nanoseconds, so time.sleep's own upper bound is
    # 2^63 ns (9_223_372_036.854775807 s).
    TIME_SLEEP_MAX_SECONDS = 9_223_372_036_i128
    # datetime's own year range in UTC epoch seconds: 0001-01-01T00:00:00
    # and 9999-12-31T23:59:59. A timedelta that stays inside its own
    # bounds can still push `now + timedelta` past either end, which is
    # CPython's OverflowError("date value out of range").
    DATETIME_MIN_UNIX = -62_135_596_800_i128
    DATETIME_MAX_UNIX = 253_402_300_799_i128

    def execute : PluginResult
      # Ansible's action plugin converts each numeric arg with int()
      # before anything else, in this exact order (connect_timeout, delay,
      # sleep, timeout), so a non-numeric value fails the task (even in
      # check mode) before any connection attempt rather than silently
      # falling back to the default. The conversion is Python's own over
      # the YAML type the playbook wrote: an unquoted `timeout: 1.9`
      # truncates, `timeout: true` becomes 1, and an explicit null is
      # int(None)'s TypeError, not the "invalid literal" a bare string
      # would raise.
      converted = converted_args
      return conversion_failure(converted) if converted.is_a?(String)
      connect_timeout = converted[:connect_timeout]
      delay = converted[:delay]
      sleep_interval = converted[:sleep_interval]
      timeout = converted[:timeout]

      start_monotonic = Time.instant

      if true?(@params["_ansible_check_mode"]?)
        # Ansible 2.19.11's check-mode registered wait_for_connection shape
        # (live-verified via {{ r.keys() | list | to_json }}): skipped,
        # failed, changed - no msg key. The wire omits changed
        # (omit_changed) so normalize_module_result backfills failed THEN
        # changed onto the registered result, producing Ansible's tail
        # (same pattern as ping/getent/wait_for).
        #
        # There is deliberately NO "remote module (...) does not support
        # check mode" text here (issue #2678, re-verified vs 2.21.6 with
        # both the bare and ansible.builtin spellings): Ansible's
        # wait_for_connection action plugin returns dict(skipped=True)
        # with no msg, unlike wait_for whose module emits that text
        # quoting _task.action. Naming the module from _module_name (the
        # resolved FQCN) or _ansible_action_name (the written spelling)
        # would both invent a msg key real never sends.
        return PluginResult.new(changed: false, failed: false,
          msg: "", omit_changed: true,
          skipped: true)
      end

      # One unconditional sleep before the loop, matching Ansible. Python's
      # time.sleep raises ValueError for a negative value and OverflowError
      # past PyTime_t's int64-nanosecond range; real lets both escape the
      # action plugin, so the task fails with that exception's text.
      if delay != 0
        if error = time_sleep_error(delay)
          return PluginResult.new(changed: false, failed: true,
            msg: "Task failed: #{error}")
        end
        sleep delay.to_i64.seconds
      end

      # do_until_success_or_timeout first builds datetime.now(utc) +
      # timedelta(seconds=timeout) - after the delay sleep - so timedelta's
      # own overflows fire first, then a result outside datetime's year
      # range, and only then the while condition.
      if error = timedelta_seconds_error(timeout)
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: #{error}")
      end
      if error = datetime_seconds_error(timeout)
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: #{error}")
      end
      # That deadline check runs BEFORE the first attempt, so a
      # non-positive timeout never runs one - and its `raise
      # TimedOutException(... error ...)` then reads the never-assigned
      # `error` local, which Python 3.13 reports as this UnboundLocalError
      # (live-verified vs 2.21.6).
      if timeout <= 0
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: cannot access local variable 'error' where it is not associated with a value")
      end

      # The deadline is tracked as elapsed time rather than Instant +
      # span: timedelta accepts up to 999999999 days, far past
      # Time::Span's ~292-year int64-nanosecond range, and a valid
      # `timeout:` must still succeed. Flooring the elapsed seconds
      # compares exactly like real's microsecond `now < start + timeout`
      # against an integer-second deadline.
      loop_started = Time.instant
      last_probe_failure : String? = nil

      loop do
        break if (Time.instant - loop_started).total_seconds.to_i64.to_i128 >= timeout
        ok, probe_failure = probe_connection(connect_timeout)
        if ok
          # Ansible 2.19.11's registered wait_for_connection shape
          # (live-verified via {{ r.keys() | list | to_json }} on a local
          # connection): elapsed, failed, changed. The wire carries only
          # elapsed (Ansible's exit_json passes none of the others);
          # normalize_module_result backfills failed THEN changed onto
          # the registered result - same pattern as ping/getent/wait_for.
          return PluginResult.new(changed: false, failed: false, msg: "",
            omit_changed: true,
            elapsed: elapsed_since(start_monotonic))
        end
        last_probe_failure = probe_failure
        # Ansible's except handler sleeps the FULL sleep value before
        # re-checking the deadline, so a sleep: larger than the remaining
        # budget still runs out in full (timeout: 1, sleep: 5 makes the
        # task take five seconds). An exception out of time.sleep in that
        # handler is not caught by the helper's own try/except, so a
        # negative/too-large sleep only fails when a probe actually
        # failed.
        if error = time_sleep_error(sleep_interval)
          # Raised inside the helper's own except handler, so Python
          # attaches the probe failure as an implicit exception context -
          # real renders that as a "<<< caused by >>>" section whose leaf
          # repeats this exception's text (live-verified vs 2.21.6 on a
          # dead ssh transport). The delay: path above is outside that
          # handler and stays collapsed.
          return PluginResult.new(changed: false, failed: true,
            msg: "Task failed: #{error}",
            _ansible_error_handling_context: error)
        end
        sleep sleep_interval.to_i64.seconds if sleep_interval > 0
      end

      timeout_result(start_monotonic, last_probe_failure)
    end

    # The four converted args in the action plugin's own order, or the
    # first Python exception text int() raised (which wins over every
    # later check).
    private def converted_args : NamedTuple(connect_timeout: Int128, delay: Int128, sleep_interval: Int128, timeout: Int128) | String
      connect_timeout = int_arg("connect_timeout", 5)
      return connect_timeout if connect_timeout.is_a?(String)
      delay = int_arg("delay", 0)
      return delay if delay.is_a?(String)
      sleep_interval = int_arg("sleep", 1)
      return sleep_interval if sleep_interval.is_a?(String)
      timeout = int_arg("timeout", 600)
      return timeout if timeout.is_a?(String)
      {connect_timeout: connect_timeout, delay: delay, sleep_interval: sleep_interval, timeout: timeout}
    end

    # The parsed value, or the Python exception text int() raised.
    private def int_arg(name : String, default : Int32) : Int128 | String
      value, error = Krikri.python_int_arg(wire_value(name), default.to_i64)
      error.nil? ? value.as(Int128) : error
    end

    # Rebuilds the marked wire form BasePlugin's param parse consumed, so
    # the shared int() helper sees the YAML type the playbook wrote rather
    # than its demoted text.
    private def wire_value(name : String) : String?
      return Krikri::NONE_SENTINEL if explicit_null_param?(name)
      if native = non_string_param(name)
        return Krikri::NON_STRING_PARAM_PREFIX + native.to_json
      end
      @params[name]?
    end

    # Ansible's action plugin lets int()'s own exception escape run(), so
    # the task executor reports it verbatim wrapped as "Task failed:
    # <exc>" - naming the offending VALUE, not the parameter.
    private def conversion_failure(error : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "Task failed: #{error}")
    end

    # Python's time.sleep validation: ValueError below zero, OverflowError
    # past the int64-nanosecond PyTime_t limit.
    private def time_sleep_error(seconds : Int128) : String?
      return "sleep length must be non-negative" if seconds < 0
      if seconds > TIME_SLEEP_MAX_SECONDS
        return "timestamp too large to convert to C PyTime_t"
      end
      nil
    end

    # timedelta(seconds: n)'s own overflows, in CPython's order: the day
    # count converts through a C int first (2^31 days), then the
    # 999999999-day range check runs. The day count is floor division,
    # which is Python's timedelta normalisation.
    private def timedelta_seconds_error(seconds : Int128) : String?
      if seconds >= TIMEDELTA_C_INT_SECONDS || seconds < -TIMEDELTA_C_INT_SECONDS
        return "Python int too large to convert to C int"
      end
      if seconds > TIMEDELTA_MAX_SECONDS || seconds < TIMEDELTA_MIN_SECONDS
        return "days=#{seconds // 86_400}; must have magnitude <= 999999999"
      end
      nil
    end

    # `datetime.now(timezone.utc) + timedelta(seconds: n)` past year 9999
    # or before year 1.
    private def datetime_seconds_error(seconds : Int128) : String?
      target = Time.utc.to_unix.to_i128 + seconds
      return "date value out of range" if target > DATETIME_MAX_UNIX || target < DATETIME_MIN_UNIX
      nil
    end

    # Ansible's action plugin raises
    # TimedOutException("timed out waiting for ping module test: <last
    # error>") and turns that into the failed result's msg (plus elapsed,
    # whole seconds since task start). The last error is the exception the
    # final ping attempt raised: for an unreachable ssh transport that is
    # the connection plugin's own "Failed to connect to the host via ssh:
    # <ssh stderr>", which the probe preserves. A ping module that fails
    # on a working transport (a missing interpreter, notably) stays the
    # generic "ping test failed" text because this engine's probe is
    # native.
    private def timeout_result(start_monotonic : Time::Instant, probe_failure : String?) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "timed out waiting for ping module test: #{probe_failure || "ping test failed"}",
        elapsed: elapsed_since(start_monotonic)
      )
    end

    # Whole seconds, matching Ansible's own `elapsed.seconds` timedelta
    # read (timedelta.seconds is the seconds component after whole days,
    # NOT the 0..59 minute component Crystal's Time::Span#seconds gives -
    # a 61-second delay reports elapsed 61, not 1).
    private def elapsed_since(start_monotonic : Time::Instant) : Int32
      Krikri.python_timedelta_seconds(Time.instant - start_monotonic).to_i32
    end

    # A trivial no-op command, same purpose as Ansible's own
    # connection-plugin ping: succeeds iff the connection itself works,
    # regardless of what's actually on the target. Any exception (SSH
    # process spawn failure, refused connection, DNS not yet up after a
    # reboot) is treated as "not connected yet", not a plugin crash.
    private def probe_connection(connect_timeout : Int128) : {Bool, String?}
      # real's ping test hands connect_timeout to the connection plugin,
      # which never validates it: a negative or zero value merely makes
      # each ssh attempt fail at once (live-verified vs 2.21.6 on a dead
      # ssh transport - the task still times out with the ssh detail),
      # never an exception of its own. Our ssh process timeout cannot
      # express that (a negative span never fires, a zero one would kill
      # a reachable host's probe instantly), so clamp to 1s: a dead
      # transport refuses well inside it, and the deadline loop's own
      # elapsed accounting bounds the overshoot on a live one.
      bounded = connect_timeout.clamp(1_i128, Int32::MAX.to_i128).to_i32
      result = remote_exec("true", timeout: bounded)
      return {true, nil} if result[:exit_code] == 0
      {false, ssh_probe_failure(result)}
    rescue
      {false, nil}
    end

    # The "Failed to connect to the host via ssh: <detail>" text real's
    # connection plugin raises when the transport itself fails (an ssh
    # 255 / connection refused), or nil when the probe merely exited
    # nonzero with the connection up.
    private def ssh_probe_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : String?
      return nil if local_connection?
      return nil unless SSHManager.connection_level_failure?(result[:exit_code], result[:stderr], result[:stdout])
      detail = {result[:stderr], result[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
      "Failed to connect to the host via ssh: #{detail}".rstrip
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::WaitForConnectionPlugin.new(config)
plugin.run
