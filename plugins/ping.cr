#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"

module Krikri
  # Ping plugin - trivial connectivity check, matches
  # ansible.builtin.ping exactly.
  #
  # Entirely unimplemented before - robertdebock.test_connection's own
  # "Ping with become" task silently dropped instead of running.
  #
  # Ansible module: returns {"ping": data} where data defaults to "pong",
  # UNLESS data == "crash", which raises an exception (a real, deliberate
  # module-level failure path used to test error handling, not something
  # normal roles trigger). Never reports changed.
  class PingPlugin < BasePlugin
    def execute : PluginResult
      data = @params["data"]? || "pong"

      # `data: crash` raises out of the module body, so real reports a
      # module CRASH - msg carries the "Task failed: Module failed:
      # <str(exc)>" chain and `exception` is set - not a module fail_json
      # with the bare message (live-verified vs 2.21.6 through the
      # registered result; see
      # test/fixtures/divergence/2626-ping-crash-result-shape).
      if data == "crash"
        return PluginResult.module_crash("boom")
      end

      # Ansible's registered ping result runs ping, failed, changed
      # (live-verified vs 2.19.11 via `{{ r | to_json }}`). Ansible's module
      # wire carries ONLY {ping} - exit_json passes no changed, and the
      # task executor backfills failed, changed at the tail - so the
      # wire omits changed too (omit_changed) and normalize_module_result
      # appends the same failed, changed tail on register.
      PluginResult.new(changed: false, failed: false, msg: "", ping: data, omit_changed: true, key_order: ["ping"])
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::PingPlugin.new(config)
plugin.run
