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
    def execute : PluginResult
      # Ansible's action plugin converts each numeric arg with int()
      # before anything else, in this exact order (connect_timeout, delay,
      # sleep, timeout), so a non-numeric value fails the task (even in
      # check mode) before any connection attempt rather than silently
      # falling back to the default.
      connect_timeout = int_arg("connect_timeout", 5)
      return invalid_int_result("connect_timeout") unless connect_timeout

      delay = int_arg("delay", 0)
      return invalid_int_result("delay") unless delay

      sleep_interval = int_arg("sleep", 1)
      return invalid_int_result("sleep") unless sleep_interval

      timeout = int_arg("timeout", 600)
      return invalid_int_result("timeout") unless timeout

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

      # One unconditional sleep before the loop, matching Ansible.
      sleep delay.seconds if delay > 0

      deadline = Time.instant + timeout.seconds

      loop do
        if probe_connection(connect_timeout)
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

        return timeout_result(start_monotonic) if Time.instant >= deadline

        remaining = (deadline - Time.instant).total_seconds
        sleep [sleep_interval, remaining.to_i].min.clamp(0..).seconds
      end
    end

    private def int_arg(name : String, default : Int32) : Int32?
      raw = @params[name]?
      return default unless raw
      raw.to_i?
    end

    # Ansible's action plugin lets int()'s own ValueError escape run(), so
    # the task executor reports it verbatim - naming the offending VALUE,
    # not the parameter - wrapped as "Task failed: <exc>". Emit that exact
    # string so the fatal msg matches; ResultDisplay strips the prefix for
    # the [ERROR] brief.
    private def invalid_int_result(name : String) : PluginResult
      value = @params[name]? || ""
      PluginResult.new(changed: false, failed: true,
        msg: "Task failed: invalid literal for int() with base 10: '#{value}'")
    end

    # Ansible's action plugin raises
    # TimedOutException("timed out waiting for ping module test: ping
    # test failed") and turns that into the failed result's msg (plus
    # elapsed, whole seconds since task start).
    private def timeout_result(start_monotonic : Time::Instant) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "timed out waiting for ping module test: ping test failed",
        elapsed: elapsed_since(start_monotonic)
      )
    end

    # Whole seconds, matching Ansible's own `elapsed.seconds`
    # timedelta read (not total_seconds - values wrap past hours there
    # too).
    private def elapsed_since(start_monotonic : Time::Instant) : Int32
      (Time.instant - start_monotonic).seconds
    end

    # A trivial no-op command, same purpose as Ansible's own
    # connection-plugin ping: succeeds iff the connection itself works,
    # regardless of what's actually on the target. Any exception (SSH
    # process spawn failure, refused connection, DNS not yet up after a
    # reboot) is treated as "not connected yet", not a plugin crash.
    private def probe_connection(connect_timeout : Int32) : Bool
      remote_exec("true", timeout: connect_timeout)[:exit_code] == 0
    rescue
      false
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::WaitForConnectionPlugin.new(config)
plugin.run
