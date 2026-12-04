#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/plugin_helpers/sefcontext_commands"

module Krikri
  # sefcontext plugin (community.general.sefcontext) - manages SELinux
  # file context mapping definitions via the `semanage fcontext` CLI,
  # the same tool the Ansible module's libsemanage binding drives.
  # Params (Ansible module's argument spec, declaration order):
  # - target: required (alias path). The path expression.
  # - ftype: one of a/b/c/d/f/l/p/s, default "a" (all files).
  # - setype: SELinux type. Required for state=present unless
  #   substitute: is given; mutually exclusive with it.
  # - substitute (alias equal): path-equivalence target; mutually
  #   exclusive with setype/ftype/seuser/selevel.
  # - seuser: default system_u on add, existing value on modify.
  # - selevel (alias serange): default s0 on add, existing on modify.
  # - state: present (default) / absent.
  # - reload: bool, default true (the CLI reloads the running policy on
  #   every commit; there is no way to suppress that from `semanage`).
  # - ignore_selinux_state: skip the getenforce pre-check.
  #
  # AnsibleModule setup surface (live-verified against the real
  # module via the podman-diff sefcontext case): missing required-args,
  # then choices/bool conversion in spec declaration order, then
  # mutually-exclusive pairs in tuple order (ONE pair per error, first
  # match wins), then required_if - which uses the all=True variant, so
  # Ansible's wording is "state is present but any of the following are
  # missing: setype, substitute" - then unsupported params (sorted).
  # All of that runs BEFORE the SELinux-enabled gate.
  #
  # The Ansible module never relabels existing files (its own documented
  # note) - a mapping change is persistent policy only, and idempotency
  # compares the exact (target, ftype) record's type/user/range.
  class SefcontextPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Ansible's argument_spec, declaration order, with aliases.
    SPEC = {
      "ignore_selinux_state" => %w[],
      "target"               => %w[path],
      "ftype"                => %w[],
      "setype"               => %w[],
      "substitute"           => %w[equal],
      "seuser"               => %w[],
      "selevel"              => %w[serange],
      "state"                => %w[],
      "reload"               => %w[],
    }

    FTYPE_CHOICES = %w[a b c d f l p s]

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      # Real sefcontext.py's import gates (module level, before anything
      # else): `import selinux` -> missing_required_lib("libselinux-python"),
      # then `import seobject` -> missing_required_lib("policycoreutils-python").
      # A target whose python lacks the SELinux bindings fails with
      # those exact messages before any getenforce/semanage logic runs -
      # this plugin is native, so it used to sail past to its own
      # "SELinux is disabled on this host." failure instead.
      if gate = Krikri.missing_python_library("libselinux-python", "selinux", Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end
      if gate = Krikri.missing_python_library("policycoreutils-python", "seobject", Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end

      target = (@params["target"]? || @params["path"]?).not_nil!
      setype = @params["setype"]?
      substitute = @params["substitute"]? || @params["equal"]?
      ftype = @params["ftype"]? || "a"
      seuser = @params["seuser"]?
      serange = @params["selevel"]? || @params["serange"]?
      state = @params["state"]? || "present"
      ignore_selinux_state = true?(@params["ignore_selinux_state"]?)
      check_mode = true?(@params["_ansible_check_mode"]?)

      unless ignore_selinux_state
        enforce = remote_exec("getenforce")
        if enforce[:exit_code] != 0 || enforce[:stdout].strip.downcase == "disabled"
          return PluginResult.new(changed: false, failed: true, msg: "SELinux is disabled on this host.")
        end
      end

      if substitute
        return manage_substitute(target, substitute, state, check_mode)
      end
      manage_fcontext(target, ftype, setype, seuser, serange, state, check_mode)
    end

    private def manage_substitute(target : String, substitute : String, state : String, check_mode : Bool) : PluginResult
      rc, listing, err = capture_semanage(["semanage", "fcontext", "-C", "-l"])
      return PluginResult.new(changed: false, failed: true, msg: "Failed to list SELinux file context substitutions: #{err.strip}") unless rc == 0

      existing = Krikri::PluginHelpers::SefcontextCommands.parse_equivalences(listing)[target]?
      if state == "absent"
        return PluginResult.new(changed: false, failed: false, msg: "") unless existing
        # semanage_fcontext_delete only drops the equivalence when the
        # stored substitute is the one asked for - a different mapping
        # on the same target is left alone (live-verified: an existing
        # "defaub = oldsub" stays put for state=absent with substitute
        # nmgmed, reported as ok).
        return PluginResult.new(changed: false, failed: false, msg: "") unless existing == substitute
        run!(["semanage", "fcontext", "-d", target], "delete SELinux file context substitution", check_mode)
        res = PluginResult.new(changed: true, failed: false, msg: "")
        res.diff = prepared_diff(Krikri::PluginHelpers::SefcontextCommands.delete_substitution_diff(target, existing))
        return res
      end

      return PluginResult.new(changed: false, failed: false, msg: "") if existing == substitute
      modify = !existing.nil?
      run!(Krikri::PluginHelpers::SefcontextCommands.add_equal_command(target, substitute, modify),
        "#{modify ? "modify" : "add"} SELinux file context substitution", check_mode)

      res = PluginResult.new(changed: true, failed: false, msg: "")
      res.diff = prepared_diff(if orig = existing
        Krikri::PluginHelpers::SefcontextCommands.change_substitution_diff(target, orig, substitute)
      else
        Krikri::PluginHelpers::SefcontextCommands.add_substitution_diff(target, substitute)
      end)
      res.extra["target"] = JSON::Any.new(target)
      res.extra["substitute"] = JSON::Any.new(substitute)
      res
    end

    private def manage_fcontext(target : String, ftype : String, setype : String?, seuser : String?, serange : String?, state : String, check_mode : Bool) : PluginResult
      rc, listing, err = capture_semanage(["semanage", "fcontext", "-l"])
      return PluginResult.new(changed: false, failed: true, msg: "Failed to list SELinux file context mappings: #{err.strip}") unless rc == 0

      ftype_str = Krikri::PluginHelpers::SefcontextCommands::FILE_TYPE_STR[ftype]
      existing = Krikri::PluginHelpers::SefcontextCommands.parse_listing(listing).find do |record|
        record.target == target && record.ftype_str == ftype_str
      end

      if state == "absent"
        return PluginResult.new(changed: false, failed: false, msg: "") unless existing
        res = PluginResult.new(changed: true, failed: false, msg: "")
        orig_seuser, orig_serole, orig_setype, orig_serange = split_context(existing.context)
        res.diff = prepared_diff(Krikri::PluginHelpers::SefcontextCommands.delete_fcontext_diff(
          target, ftype, orig_seuser, orig_serole, orig_setype, orig_serange))
        run!(Krikri::PluginHelpers::SefcontextCommands.delete_command(target, ftype),
          "delete SELinux file context mapping", check_mode)
        return res
      end

      orig_seuser, orig_serole, orig_setype, orig_serange = existing ? split_context(existing.context) : {nil, nil, nil, nil}
      eff_seuser = seuser || orig_seuser || "system_u"
      eff_serange = serange || orig_serange || "s0"
      eff_setype = setype.not_nil!

      if existing && eff_setype == orig_setype && eff_seuser == orig_seuser && eff_serange == orig_serange
        return PluginResult.new(changed: false, failed: false, msg: "")
      end

      res = PluginResult.new(changed: true, failed: false, msg: "")
      if existing
        run!(Krikri::PluginHelpers::SefcontextCommands.modify_command(target, eff_setype, ftype, eff_seuser, eff_serange),
          "modify SELinux file context mapping", check_mode)
        res.diff = prepared_diff(Krikri::PluginHelpers::SefcontextCommands.change_fcontext_diff(
          target, ftype, orig_seuser, orig_serole, orig_setype, orig_serange,
          seuser || orig_seuser, eff_setype, serange || orig_serange))
      else
        run!(Krikri::PluginHelpers::SefcontextCommands.add_command(target, eff_setype, ftype, eff_seuser, eff_serange),
          "add SELinux file context mapping", check_mode)
        res.diff = prepared_diff(Krikri::PluginHelpers::SefcontextCommands.add_fcontext_diff(
          target, ftype, eff_seuser, eff_setype, eff_serange))
      end

      res.extra["target"] = JSON::Any.new(target)
      res.extra["ftype"] = JSON::Any.new(ftype)
      res.extra["setype"] = JSON::Any.new(eff_setype)
      res.extra["seuser"] = JSON::Any.new(eff_seuser)
      res.extra["serange"] = JSON::Any.new(eff_serange)
      res
    end

    # The module's diff_mode payload: a self-built "prepared" block that
    # Ansible's callback prints verbatim. nil when diff mode is off.
    private def prepared_diff(text : String) : JSON::Any?
      return nil unless @diff_mode
      JSON.parse({"prepared" => text}.to_json)
    end

    # Splits a "seuser:role:setype:range" context string; "<<None>>"
    # maps to no user/role/type/range at all (the Ansible module's nil
    # fields). The role is only needed by the diff-mode prepared blocks.
    private def split_context(context : String) : {String?, String?, String?, String?}
      return {nil, nil, nil, nil} if context == "<<None>>"
      parts = context.split(':')
      return {nil, nil, nil, nil} unless parts.size >= 3
      {parts[0], parts[1], parts[2], parts[3]?}
    end

    # AnsibleModule setup surface, live-verified via the podman-diff
    # sefcontext case: missing required-args (sorted plural), then
    # choices/bool conversion in spec declaration order, then the
    # mutually-exclusive tuples in their own order (one per error,
    # canonical name on both sides - Ansible prints selevel for the
    # selevel/serange alias), then required_if's all=True wording
    # ("but any of the following are missing"), then unsupported params
    # (sorted, single trailing parenthetical of all aliases).
    private def validate_arguments : PluginResult?
      target = @params["target"]? || @params["path"]?
      return missing_required_error(["target"]) unless target

      if ftype = @params["ftype"]?
        unless FTYPE_CHOICES.includes?(ftype)
          return choices_error("ftype", FTYPE_CHOICES, ftype)
        end
      end

      if state = @params["state"]?
        unless ["absent", "present"].includes?(state)
          return choices_error("state", %w[absent present], state)
        end
      end

      {"reload", "ignore_selinux_state"}.each do |param|
        if raw = @params[param]?
          return bool_type_error(param, raw) unless bool_convertible?(raw)
        end
      end

      substitute = @params["substitute"]? || @params["equal"]?
      if substitute
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: setype|substitute") if @params["setype"]?
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: substitute|ftype") if @params["ftype"]?
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: substitute|seuser") if @params["seuser"]?
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: substitute|selevel") if @params["selevel"]? || @params["serange"]?
      end

      state = @params["state"]? || "present"
      if state == "present" && !@params["setype"]? && !substitute
        return PluginResult.new(changed: false, failed: true,
          msg: "state is present but any of the following are missing: setype, substitute")
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.sefcontext", unsupported, SPEC)
        end
      end

      nil
    end

    private def capture_semanage(cmd : Array(String)) : {Int32, String, String}
      out_io = IO::Memory.new
      err_io = IO::Memory.new
      status = Process.run(cmd[0], cmd[1..], output: out_io, error: err_io)
      {status.success? ? 0 : 1, out_io.to_s, err_io.to_s}
    end

    private def run!(cmd : Array(String), what : String, check_mode : Bool) : Nil
      return if check_mode
      result = capture_semanage(cmd)
      unless result[0] == 0
        raise "#{what} failed: #{result[2].strip}"
      end
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::SefcontextPlugin.new(config)
plugin.run
