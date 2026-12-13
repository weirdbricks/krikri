#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/plugin_helpers/zfs_commands"

module Krikri
  # zfs plugin (community.general.zfs) - manages ZFS filesystems,
  # volumes and snapshots through the `zfs` CLI, mirroring the real
  # module's Zfs class. Params:
  # - name: required. Dataset/volume/snapshot name (rpool/myfs,
  #   rpool/myvol, rpool/myfs@snap).
  # - state: required. present / absent.
  # - origin: snapshot to clone from (state=present only; mutually
  #   exclusive with a snapshot name).
  # - extra_zfs_properties: dict of zfs properties (volsize ->
  #   -V, volblocksize -> -b, everything else -o k=v at create time;
  #   `zfs set` on an existing dataset). Python-style bools are
  #   normalized to on/off like the Ansible module.
  #
  # Idempotency: present against an existing dataset compares each
  # requested property's current value (via `zfs get`) and only sets
  # the ones that differ, then re-reads every requested property and
  # fails if one is still absent. Absent destroys with -R only when
  # the dataset exists.
  class ZfsPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Real's argument_spec (community.general.zfs 12.5.0), declaration
    # order - drives AnsibleModule's construction-time validation.
    private ZFS_SPEC = {
      "name"                 => [] of String,
      "state"                => [] of String,
      "origin"               => [] of String,
      "extra_zfs_properties" => [] of String,
    }

    private ZFS_STATES = %w[absent present]

    # The registered success shape: exit_json(**result) with result
    # built as dict(name=, state=), then diff, then the
    # extra_zfs_properties, then changed - [name, state, diff, ...,
    # changed, failed]. The Ansible module never passes msg on a
    # success exit.
    private ZFS_KEY_ORDER_BASE = %w[name state diff]

    # Ansible's fail_json kwargs (cmd, rc, stdout, stderr - basic.py's
    # run_command(check_rc=True) failure) lead the registered result,
    # then failed/msg, then the stdout_lines/stderr_lines basic.py
    # derives, then changed/exception.
    private ZFS_FAIL_KEY_ORDER = %w[cmd rc stdout stderr failed msg stdout_lines stderr_lines changed exception]

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      if error = validate_arguments
        return error
      end

      name = @params["name"] || ""
      state = @params["state"] || ""
      origin_value = @params["origin"]?
      origin = origin_value.nil? || origin_value.empty? ? nil : origin_value
      properties = parse_properties
      check_mode = true?(@params["_ansible_check_mode"]?)

      # Real's main() runs this check before Zfs.__init__ does the
      # binary lookup, so origin-on-snapshot wins even on a host
      # without the zfs binaries.
      if origin && !origin.empty? && name.includes?('@')
        return PluginResult.new(changed: false, failed: true, msg: "cannot specify origin when operating on a snapshot")
      end

      zfs_path = find_required_binary("zfs")
      unless zfs_path
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("zfs", @bin_searched_paths))
      end
      zpool_path = find_required_binary("zpool")
      unless zpool_path
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("zpool", @bin_searched_paths))
      end

      pool = name.split('/')[0].split('@')[0]
      solaris, enhanced = solaris_and_enhanced?(zpool_path, pool, name)
      return solaris if solaris.is_a?(PluginResult)

      changed = false
      if state == "present"
        if exists?(zfs_path, name)
          diff = {"before" => JSON::Any.new({"extra_zfs_properties" => JSON::Any.new({} of String => JSON::Any)} of String => JSON::Any),
                  "after"  => JSON::Any.new({"extra_zfs_properties" => JSON::Any.new({} of String => JSON::Any)} of String => JSON::Any)}
          known = list_properties(zfs_path, name, enhanced)
          properties.each do |prop, value|
            current = property_value(zfs_path, name, prop, known, enhanced)
            next if current == value
            diff["before"].as_h["extra_zfs_properties"].as_h[prop] = current ? JSON::Any.new(current) : JSON::Any.new(nil)
            diff["after"].as_h["extra_zfs_properties"].as_h[prop] = JSON::Any.new(value)
            unless check_mode
              if failure = run_checked(zfs_path, PluginHelpers::ZfsCommands.set_property_command(name, prop, value))
                return failure
              end
            end
          end
          unless check_mode
            updated = list_properties(zfs_path, name, enhanced)
            properties.each do |prop, _value|
              current = property_value(zfs_path, name, prop, updated, enhanced)
              if current.nil?
                return PluginResult.new(changed: false, failed: true,
                  msg: "zfsprop was not present after being successfully set: #{prop}")
              end
              if diff["before"].as_h["extra_zfs_properties"].as_h.has_key?(prop) &&
                 diff["before"].as_h["extra_zfs_properties"].as_h[prop].raw != current
                changed = true
              end
              if diff["after"].as_h["extra_zfs_properties"].as_h.has_key?(prop)
                diff["after"].as_h["extra_zfs_properties"].as_h[prop] = JSON::Any.new(current)
              end
            end
          else
            changed = properties.any? do |prop, value|
              property_value(zfs_path, name, prop, known, enhanced) != value
            end
          end
          diff["before_header"] = JSON::Any.new(name)
          diff["after_header"] = JSON::Any.new(name)
          return success_result(name, state, JSON::Any.new(diff), properties, changed)
        else
          diff = JSON.parse({
            "before" => {"state" => "absent"},
            "after"  => {"state" => state},
          }.to_json).as_h
          diff["before_header"] = JSON::Any.new(name)
          diff["after_header"] = JSON::Any.new(name)
          unless check_mode
            if cmd = PluginHelpers::ZfsCommands.create_command(name, properties, origin)
              if failure = run_checked(zfs_path, cmd)
                return failure
              end
            end
          end
          return success_result(name, state, JSON::Any.new(diff), properties, true)
        end
      elsif exists?(zfs_path, name)
        diff = JSON.parse({
          "before" => {"state" => "present"},
          "after"  => {"state" => "absent"},
        }.to_json).as_h
        diff["before_header"] = JSON::Any.new(name)
        diff["after_header"] = JSON::Any.new(name)
        unless check_mode
          if failure = run_checked(zfs_path, PluginHelpers::ZfsCommands.destroy_command(name))
            return failure
          end
        end
        return success_result(name, state, JSON::Any.new(diff), properties, true)
      else
        # Real: result["diff"] = {} (still gets the before/after headers
        # assigned onto it).
        diff = JSON.parse("{}").as_h
        diff["before_header"] = JSON::Any.new(name)
        diff["after_header"] = JSON::Any.new(name)
        return success_result(name, state, JSON::Any.new(diff), properties, false)
      end
    end

    # AnsibleModule construction: required params, the state choices
    # and the dict conversion for extra_zfs_properties, then
    # unsupported params - real's check order (arg_spec.py accumulates
    # the UnsupportedError last, so a missing required argument or a
    # bad value beats a typo'd extra param, live-verified vs 2.21.6).
    private def validate_arguments : PluginResult?
      missing = %w[name state].reject { |arg| @params[arg]? }
      unless missing.empty?
        return PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: #{missing.sort.join(", ")}")
      end

      state = @params["state"] || ""
      unless ZFS_STATES.includes?(state)
        return choices_error("state", ZFS_STATES, state)
      end

      if error = dict_properties_error
        return error
      end
      unsupported = unsupported_param_keys(@params, ZFS_SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_module_name, unsupported, ZFS_SPEC)
      end

      nil
    end

    # Real's check_type_dict for the one dict-typed option: a JSON
    # object or a k=v string converts, anything else fails inside the
    # type pass - before the unsupported-parameters check, so a bogus
    # extra param cannot mask it.
    private def dict_properties_error : PluginResult? # ameba:disable Metrics/CyclomaticComplexity
      raw = @params["extra_zfs_properties"]?
      return nil unless raw

      parsed = JSON.parse(raw) rescue nil
      case parsed.try(&.raw)
      when Hash
        nil
      when Array, Int64, Float64, Bool
        value = parsed.try(&.raw)
        type = value.is_a?(Array) ? "list" : value.is_a?(Int64) ? "int" : value.is_a?(Float64) ? "float" : "bool"
        dict_type_error(type, "<class '#{type}'> cannot be converted to a dict")
      when String, Nil
        text = raw
        return nil if text.strip.starts_with?("{") && (JSON.parse(text) rescue nil).try(&.as_h?)
        return nil if text.includes?("=")
        dict_type_error("str", "dictionary requested, could not parse JSON or key=value")
      end
    end

    private def dict_type_error(type_name : String, detail : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'extra_zfs_properties' is of type #{type_name} and we were unable to convert to dict: #{detail}")
    end

    private def invoked_module_name : String
      @params["_ansible_action_name"]? || @params["_module_name"]? || "community.general.zfs"
    end

    # The Solaris-only enhanced-sharing probe: a non-SunOS kernel is
    # OpenZFS by definition in real, so only SunOS pays the first
    # `zpool get version` (run_command(check_rc=True)) and, when that
    # does not report 5000, a second one for the >= 34 check.
    private def solaris_and_enhanced?(zpool_path : String, pool : String, name : String) : {PluginResult | Bool, Bool}
      return {false, false} unless remote_exec("uname -s 2>/dev/null")[:stdout].strip == "SunOS"

      version, failure = zpool_version(zpool_path, pool, name)
      return {failure, false} if failure
      token = version || ""
      return {true, false} if PluginHelpers::ZfsCommands.openzfs?(token)

      version2, failure2 = zpool_version(zpool_path, pool, name)
      return {failure2, false} if failure2
      {true, PluginHelpers::ZfsCommands.enhanced_sharing?(version2 || "")}
    end

    private def zpool_version(zpool_path : String, pool : String, name : String) : {String?, PluginResult?}
      cmd = [zpool_path, "get", "version", pool]
      result = remote_exec(shell_join(cmd))
      if result[:exit_code] != 0
        return {nil, PluginHelpers::RunCommandFailure.nonzero_exit(shell_join(cmd), result[:exit_code], result[:stdout], result[:stderr])}
      end
      token = PluginHelpers::ZfsCommands.zpool_version_token(result[:stdout])
      unless token
        return {nil, PluginResult.new(changed: false, failed: true,
          msg: "Module failed with exception: list index out of range")}
      end
      {token, nil}
    end

    # The single success exit shape: [name, state, diff, <properties...>,
    # changed] (+ the controller's failed backfill).
    private def success_result(name : String, state : String, diff : JSON::Any, properties : Hash(String, String), changed : Bool) : PluginResult
      res = PluginResult.new(changed: changed, failed: false)
      res.extra["name"] = JSON::Any.new(name)
      res.extra["state"] = JSON::Any.new(state)
      res.extra["diff"] = diff
      properties.each do |prop, value|
        res.extra[prop] = JSON::Any.new(value)
      end
      res.key_order = ZFS_KEY_ORDER_BASE + properties.keys + ["changed"]
      res
    end

    private def parse_properties : Hash(String, String)
      raw = @params["extra_zfs_properties"]?
      return {} of String => String unless raw

      result = Hash(String, String).new
      parsed = JSON.parse(raw) rescue nil
      if parsed && parsed.as_h?
        parsed.as_h.each do |key, value|
          rendered = PluginHelpers::ZfsCommands.normalize_value(value)
          # `{{ x | default(omit) }}` inside a dict-typed param can only
          # be blanked to "" by the executor's post-substitution pass (an
          # omit can't drop a key that is part of a larger value) - an
          # empty rendered value is that blanked omit, never a real ZFS
          # property (ZFS properties are set/unset by value, and "" is
          # valid for none of them), so it means "not requested".
          next if rendered.empty?
          result[key] = rendered
        end
        return result
      end
      raw.split(',').each do |pair|
        key, _, value = pair.partition("=")
        result[key.strip] = value.strip unless key.strip.empty?
      end
      result
    end

    private def exists?(zfs_path : String, name : String) : Bool
      cmd = PluginHelpers::ZfsCommands.exists_command(name)
      remote_exec(shell_join([zfs_path] + cmd[1..]))[:exit_code] == 0
    end

    private def list_properties(zfs_path : String, name : String, enhanced : Bool) : Array(String)
      cmd = PluginHelpers::ZfsCommands.list_properties_command(name, enhanced)
      result = remote_exec(shell_join([zfs_path] + cmd[1..]))
      return [] of String unless result[:exit_code] == 0
      PluginHelpers::ZfsCommands.parse_list_properties(result[:stdout])
    end

    private def property_value(zfs_path : String, name : String, prop : String, known : Array(String), enhanced : Bool) : String?
      queried = enhanced ? PluginHelpers::ZfsCommands.enhanced_property_name(prop) : prop
      return nil unless known.includes?(queried)
      cmd = PluginHelpers::ZfsCommands.property_value_command(name, queried, enhanced)
      result = remote_exec(shell_join([zfs_path] + cmd[1..]))
      return nil unless result[:exit_code] == 0
      value = result[:stdout].chomp('\n')
      value.empty? ? nil : value
    end

    # Runs a mutating zfs command the way run_command(check_rc=True)
    # does: a non-zero exit fails with msg=stderr.rstrip plus the
    # cmd/rc/stdout/stderr kwargs basic.py attaches.
    private def run_checked(zfs_path : String, cmd : Array(String)) : PluginResult?
      full = [zfs_path] + cmd[1..]
      joined = shell_join(full)
      result = remote_exec(joined)
      return nil if result[:exit_code] == 0

      failure = PluginHelpers::RunCommandFailure.nonzero_exit(full.join(' '), result[:exit_code], result[:stdout], result[:stderr])
      failure.key_order = ZFS_FAIL_KEY_ORDER
      failure
    end

    private def shell_join(args : Array(String)) : String
      args.map { |arg| Shell.quote_arg(arg) }.join(' ')
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::ZfsPlugin.new(config)
plugin.run
