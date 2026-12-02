#!/usr/bin/env crystal
# community.general.osx_defaults - probe-only port (issue #2238).
#
# ayltai.macos_setup (rocky) chain-loads ayltai.macos_preferences, whose
# settings.yml starts with `osx_defaults:` tasks and never gates them on the
# platform. Ansible resolves the bare name through ansible-core's own runtime
# redirect (ansible_builtin_runtime.yml sends osx_defaults to
# community.general.osx_defaults) and RUNS it, so on a Linux host the module's
# OSXDefaults.__init__ raises at once and the task fails the host with
# `Module failed: Unable to locate defaults executable.` (exit 2). krikri had
# no plugin for the module, so the task took the graceful unavailable-module
# skip (`skipping:`, engine-limit exit 4) and the play ran on - 63 blocks
# against real's 9. Found by krikri-role-triager in round 1796226765.
#
# Ported here: the module's AnsibleModule argument-validation surface
# (community.general 13.2.0's main() argspec, its required_if and its
# supports_check_mode) and the two get_bin_path probes __init__ runs before
# anything else - `defaults`, then `plutil` when the type needs it. That
# failure is the task's whole observable result on every host this engine
# targets.
#
# NOT ported: everything behind a successful probe (reading the current value
# through `defaults read-type`/`read`, and writing/deleting through
# `defaults write`/`delete`, including array_add and the plist export plutil
# handles dict values with). Those only run on a macOS target, where the
# `defaults` binary actually exists. A task there answers ok/changed=false
# where real reports the real work - revisit if a round lands on a macOS host.
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"

module Krikri
  class OsxDefaultsPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # main()'s argument_spec, name => aliases, in declaration order.
    SPEC = {
      "domain"     => %w[],
      "host"       => %w[],
      "key"        => %w[],
      "check_type" => %w[],
      "type"       => %w[],
      "array_add"  => %w[],
      "dict_mode"  => %w[],
      "value"      => %w[],
      "state"      => %w[],
      "path"       => %w[],
    }

    TYPE_CHOICES      = %w[array bool boolean date dict float int integer string]
    DICT_MODE_CHOICES = %w[replace add]
    STATE_CHOICES     = %w[absent list present]

    # The spec's own `path:` default - the -opt_dirs get_bin_path searches
    # ahead of $PATH.
    DEFAULT_PATH = "/usr/bin:/usr/local/bin"

    # basic.py's get_bin_path appends these to the search path when they
    # exist, after $PATH and the module's own opt_dirs.
    SYS_BIN_DIRS = %w[/sbin /usr/sbin /usr/local/sbin]

    protected def bool_params : Array(String)
      %w[check_type array_add]
    end

    def execute : PluginResult
      if error = validate_arguments
        return error
      end

      probe_binaries
    end

    # AnsibleModule construction order: the type checks in spec order, then
    # the choices checks, then the additional checks (required_if), and the
    # unsupported-parameter error last - real surfaces only the first one, so
    # a task carrying both a typo'd key and no `value:` fails required_if.
    private def validate_arguments : PluginResult?
      begin
        validate_bool_params!
      rescue error : BoolParamError
        return PluginResult.new(changed: false, failed: true, msg: error.message || "")
      end

      value_type = @params["type"]?
      if value_type && !TYPE_CHOICES.includes?(value_type)
        return choices_error("type", TYPE_CHOICES, value_type)
      end

      dict_mode = @params["dict_mode"]?
      if dict_mode && !DICT_MODE_CHOICES.includes?(dict_mode)
        return choices_error("dict_mode", DICT_MODE_CHOICES, dict_mode)
      end

      state = @params["state"]? || "present"
      if !STATE_CHOICES.includes?(state)
        return choices_error("state", STATE_CHOICES, state)
      end

      if state == "present" && !@params.has_key?("value")
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but all of the following are missing: value")
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_module_name, unsupported, SPEC)
      end

      nil
    end

    # Real's AnsibleModule self._name is the task's own action string, so its
    # unsupported-parameters message quotes the SOURCE spelling: an FQCN task
    # prints the FQCN while a bare `osx_defaults:` (the spelling every role
    # writes) prints the bare name.
    private def invoked_module_name : String
      @params["_ansible_action_name"]? || @params["_module_name"]? ||
        "community.general.osx_defaults"
    end

    # OSXDefaults.__init__ raises "Unable to locate defaults executable."
    # before any state's work, check mode included; the plutil probe that
    # follows only runs for type=dict.
    private def probe_binaries : PluginResult
      path_dirs = (@params["path"]? || DEFAULT_PATH).split(':')
      unless find_binary("defaults", path_dirs)
        return PluginResult.new(changed: false, failed: true,
          msg: "Unable to locate defaults executable.")
      end

      if (@params["type"]? || "string") == "dict" && !find_binary("plutil", path_dirs)
        return PluginResult.new(changed: false, failed: true,
          msg: "Unable to locate plutil executable (required for dict type).")
      end

      # Post-probe surface unported (see header): the module reports its own
      # unchanged result here.
      PluginResult.new(changed: false, failed: false)
    end

    # basic.py get_bin_path(name, required=False, opt_dirs=path): existing
    # opt_dirs first, then $PATH entries, then the existing sbin dirs. The
    # probe runs on the target, not in this process, so the connection's own
    # PATH is what decides - exactly like find_required_binary.
    private def find_binary(name : String, opt_dirs : Array(String)) : String?
      option_dirs = opt_dirs.map { |dir| Process.quote(dir) }.join(" ")
      script = <<-SH
        found=""
        for d in #{option_dirs} $(printf '%s' "$PATH" | tr ':' ' ') #{SYS_BIN_DIRS.join(' ')}; do
          [ -n "$d" ] || continue
          [ -d "$d" ] || continue
          if [ -z "$found" ] && [ -f "$d/#{name}" ] && [ -x "$d/#{name}" ]; then found="$d/#{name}"; fi
        done
        printf '%s' "$found"
        SH

      found = remote_exec(script)[:stdout].to_s.strip
      found.empty? ? nil : found
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::OsxDefaultsPlugin.new(config)
plugin.run
