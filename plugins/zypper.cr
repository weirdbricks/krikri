#!/usr/bin/env crystal
# community.general.zypper - probe-only port (issue #1850).
#
# billyrayvalentine.susefirewall's first task is a plain `zypper:` install.
# Under --check on a Rocky host real ansible executes
# community.general.zypper, whose command builder calls
# get_bin_path("zypper", required=True) before any package work - so real
# fails the task with
# `Failed to find required executable "zypper" in paths: ...` and the play
# stops. krikri had no zypper plugin, so the same task took the graceful
# unavailable-module skip (recap skipped=1) and the play continued to the
# next task, ending in exit 4 with a "uses unimplemented plugin: zypper"
# line.
#
# Ported here: the module's AnsibleModule argument-validation surface and
# the get_bin_path probe, including main()'s branches that decide whether
# the probe runs at all. A host without zypper now fails exactly like real.
# Issue #2541 widened that pre-probe surface from the live matrix: real
# resolves pkg/refresh aliases over the canonical keys (warning when both
# are spelled), type-checks name as list-of-str and state/type nulls as
# choices failures, maps a leading ~/ to a removal in get_want_state, and
# its unchanged exit echoes rc/name/state/update_cache - all before any
# zypper binary is needed, so all of it is observable on a zypper-less host.
# The shared pre-probe surface lives in PluginHelpers::ZypperPackage so
# plugins/package.cr's zypper dispatch uses the same validation and result
# shape (issue #3214).
#
# NOT ported: every zypper command behind a successful probe (the
# package/pattern/patch/product state machine and the XML result shapes).
# SUSE sits outside this engine's Ubuntu/RHEL-family target range
# (KNOWN_MISSING.md), and the probe failure is the whole observable surface
# on those hosts. On a host that HAS zypper a task answers ok/changed=false
# where real reports the real work - revisit if a round lands on a SUSE
# host.
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/zypper_package"

module Krikri
  class ZypperPlugin < BasePlugin
    include PluginHelpers::ZypperPackage

    # Real's AnsibleModule self._name is the task's own action string, so
    # its unsupported-parameters message quotes the SOURCE spelling: an
    # FQCN task prints the FQCN while a `collections:`-scoped bare
    # `zypper:` prints the bare name (live-verified vs 2.21.6, issue
    # #2170, same shape as #2159). The executor hands that spelling in
    # `_ansible_action_name`; `_module_name` is the resolved FQCN the task
    # was dispatched as, which only matches it for an FQCN task.
    private def invoked_module_name : String
      @params["_ansible_action_name"]? || @params["_module_name"]? ||
        "community.general.zypper"
    end

    def execute : PluginResult
      execute_zypper_package(invoked_module_name, [] of String, nil)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::ZypperPlugin.new(config)
plugin.run
