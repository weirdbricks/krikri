#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/sysvinit_module"

module Krikri
  # ansible.builtin.sysvinit - SysV service management (ansible-core's
  # modules/sysvinit.py, ported from the 2.19.11 install). The implementation
  # lives in PluginHelpers::SysvinitModule so the service action plugin can
  # dispatch to the exact same code when `use: sysvinit` or the
  # ansible_service_mgr fact selects this module.
  class SysvinitPlugin < BasePlugin
    include PluginHelpers::SysvinitModule

    def execute : PluginResult
      execute_sysvinit_module
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::SysvinitPlugin.new(config)
plugin.run
