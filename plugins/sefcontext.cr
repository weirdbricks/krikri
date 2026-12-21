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
  # - reload: bool, default true. false passes semanage's own -N
  #   (--noreload) so the persistent store changes without reloading the
  #   running policy, the CLI counterpart of seobject.set_reload(False).
  # - ignore_selinux_state: skip the getenforce pre-check.
  #
  # AnsibleModule setup surface (live-verified against real ansible-core
  # 2.21.6 + community.general 12.5.0): alias warnings, then
  # mutually-exclusive pairs (all failing groups in one message), then
  # missing required args, then bool conversion in spec declaration
  # order (ignore_selinux_state before reload), then choices in spec
  # order (ftype before state), then required_if's all=True wording
  # ("state is present but any of the following are missing: setype,
  # substitute"), then unsupported params (sorted). All of that runs
  # BEFORE the SELinux-enabled gate and the module body.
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

    MUTUALLY_EXCLUSIVE = [
      ["setype", "substitute"],
      ["substitute", "ftype"],
      ["substitute", "seuser"],
      ["substitute", "selevel"],
    ]

    FTYPE_CHOICES = %w[a b c d f l p s]

    @alias_warnings = [] of String

    def initialize(config : JSON::Any)
      super(config)
      @alias_warnings = compute_alias_warnings
      resolve_param_aliases!(SPEC)
    end

    # AnsibleModule's _handle_aliases warn()s "Both option <canonical> and
    # its alias <alias> are set." for every alias present beside its
    # canonical spelling, in spec declaration order.
    private def compute_alias_warnings : Array(String)
      SPEC.compact_map do |canonical, aliases|
        next nil unless @params.has_key?(canonical)
        alias_name = aliases.find { |name| @params.has_key?(name) }
        alias_name ? "Both option #{canonical} and its alias #{alias_name} are set." : nil
      end
    end

    def finalize_result(result : PluginResult) : PluginResult
      result = super
      return result if @alias_warnings.empty?
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      texts = @alias_warnings.dup
      existing.each do |entry|
        text = entry.as_s? || entry.to_s
        texts << text unless texts.includes?(text)
      end
      result.extra["warnings"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
      result
    end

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
      python = Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python
      if gate = Krikri.missing_python_library("libselinux-python", "selinux", python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end
      if gate = Krikri.missing_python_library("policycoreutils-python", "seobject", python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end

      target = @params["target"]? || ""
      setype = optional_str("setype")
      substitute = optional_str("substitute")
      ftype = @params["ftype"]? || "a"
      seuser = optional_str("seuser")
      serange = optional_str("selevel")
      state = @params["state"]? || "present"
      ignore_selinux_state = bool_value("ignore_selinux_state", false)
      reload = bool_value("reload", true)
      check_mode = true?(@params["_ansible_check_mode"]?)

      unless ignore_selinux_state
        # Real get_runtime_status calls libselinux's is_selinux_enabled()
        # through the module's Python interpreter; ask that same binding
        # first and fall back to getenforce only when no Python answer is
        # available (the CLI-only host shape).
        enabled = selinux_enabled_via_python(python)
        disabled = if enabled.nil?
                     enforce = remote_exec("getenforce")
                     enforce[:exit_code] != 0 || enforce[:stdout].strip.downcase == "disabled"
                   else
                     enabled == false
                   end
        if disabled
          return PluginResult.new(changed: false, failed: true, msg: "SELinux is disabled on this host.")
        end
      end

      if substitute
        manage_substitute(target, ftype, setype, substitute, state, reload, check_mode)
      else
        manage_fcontext(target, ftype, setype, seuser, serange, state, reload, check_mode)
      end
    end

    private def manage_substitute(target : String, ftype : String, setype : String?, substitute : String,
                                  state : String, reload : Bool, check_mode : Bool) : PluginResult
      rc, listing, err = capture_semanage(["semanage", "fcontext", "-C", "-l"])
      return semanage_failure(err) unless rc == 0

      raw_existing = Krikri::PluginHelpers::SefcontextCommands.parse_equivalences(listing)[target]?
      # Python truthiness: seobject's equivalence lookup returning an empty
      # string counts as no entry, exactly as `if exists:` treats it.
      existing = raw_existing && !raw_existing.empty? ? raw_existing : nil

      if state == "absent"
        unless existing && existing == substitute
          return result_absent(false, "", target, ftype, setype, substitute, state)
        end
        unless check_mode
          rc2, _, err2 = capture_semanage(
            Krikri::PluginHelpers::SefcontextCommands.delete_equal_command(target, existing, !reload))
          return semanage_failure(err2) unless rc2 == 0
        end
        diff_text = @diff_mode ? Krikri::PluginHelpers::SefcontextCommands.delete_substitution_diff(target, existing) : ""
        return result_absent(true, diff_text, target, ftype, setype, substitute, state)
      end

      if existing && existing == substitute
        return result_present(false, "", target, ftype, setype, substitute, state, nil, nil)
      end

      modify = !existing.nil?
      unless check_mode
        cmd = Krikri::PluginHelpers::SefcontextCommands.add_equal_command(target, substitute, modify, !reload)
        rc2, _, err2 = capture_semanage(cmd)
        return semanage_failure(err2) unless rc2 == 0
      end

      diff_text = ""
      if @diff_mode
        diff_text = if orig = existing
                      Krikri::PluginHelpers::SefcontextCommands.change_substitution_diff(target, orig, substitute)
                    else
                      Krikri::PluginHelpers::SefcontextCommands.add_substitution_diff(target, substitute)
                    end
      end
      result_present(true, diff_text, target, ftype, setype, substitute, state, nil, nil)
    end

    private def manage_fcontext(target : String, ftype : String, setype : String?, seuser : String?,
                                serange : String?, state : String, reload : Bool, check_mode : Bool) : PluginResult
      rc, listing, err = capture_semanage(["semanage", "fcontext", "-l"])
      return semanage_failure(err) unless rc == 0

      ftype_str = Krikri::PluginHelpers::SefcontextCommands::FILE_TYPE_STR[ftype]
      existing = Krikri::PluginHelpers::SefcontextCommands.parse_listing(listing).find do |record|
        # seobject 12.5.0 represents the <<None>> no-context mapping as a
        # None value, which the module's truthiness check treats as no
        # record at all.
        next false if record.context.downcase == "<<none>>"
        record.target == target && record.ftype_str == ftype_str
      end

      if state == "absent"
        return delete_fcontext(target, ftype, setype, existing, reload, check_mode)
      end

      if existing
        orig_seuser, orig_serole, orig_setype, orig_serange = split_context(existing.context)
        eff_seuser = seuser.nil? ? orig_seuser : seuser
        eff_serange = serange.nil? ? orig_serange : serange
        changed = setype != orig_setype || eff_seuser != orig_seuser || eff_serange != orig_serange
        diff_text = ""
        if changed
          unless check_mode
            cmd = Krikri::PluginHelpers::SefcontextCommands.modify_command(
              target, setype || "", ftype, eff_seuser || "system_u", eff_serange || "s0", !reload)
            rc2, _, err2 = capture_semanage(cmd)
            return semanage_failure(err2) unless rc2 == 0
          end
          if @diff_mode
            diff_text = Krikri::PluginHelpers::SefcontextCommands.change_fcontext_diff(
              target, ftype, orig_seuser, orig_serole, orig_setype, orig_serange,
              eff_seuser, setype || "", eff_serange)
          end
        end
        return result_present(changed, diff_text, target, ftype, setype, nil, state, eff_seuser, eff_serange)
      end

      eff_seuser = seuser.nil? ? "system_u" : seuser
      eff_serange = serange.nil? ? "s0" : serange
      unless check_mode
        cmd = Krikri::PluginHelpers::SefcontextCommands.add_command(
          target, setype || "", ftype, eff_seuser, eff_serange, !reload)
        rc2, _, err2 = capture_semanage(cmd)
        return semanage_failure(err2) unless rc2 == 0
      end
      diff_text = ""
      if @diff_mode
        diff_text = Krikri::PluginHelpers::SefcontextCommands.add_fcontext_diff(
          target, ftype, eff_seuser, setype || "", eff_serange)
      end
      result_present(true, diff_text, target, ftype, setype, nil, state, eff_seuser, eff_serange)
    end

    private def delete_fcontext(target : String, ftype : String, setype : String?, existing,
                                reload : Bool, check_mode : Bool) : PluginResult
      substitute = optional_str("substitute")
      changed = false
      diff_text = ""

      rc, listing, err = capture_semanage(["semanage", "fcontext", "-C", "-l"])
      return semanage_failure(err) unless rc == 0
      raw_substitute = Krikri::PluginHelpers::SefcontextCommands.parse_equivalences(listing)[target]?
      substitute_exists = raw_substitute && !raw_substitute.empty? ? raw_substitute : nil
      substitute_for_result = optional_str("substitute")

      if existing && substitute.nil?
        orig_seuser, orig_serole, orig_setype, orig_serange = split_context(existing.context)
        unless check_mode
          rc2, _, err2 = capture_semanage(
            Krikri::PluginHelpers::SefcontextCommands.delete_command(target, ftype, !reload))
          return semanage_failure(err2) unless rc2 == 0
        end
        changed = true
        if @diff_mode
          diff_text += Krikri::PluginHelpers::SefcontextCommands.delete_fcontext_diff(
            target, ftype, orig_seuser, orig_serole, orig_setype, orig_serange)
        end
      end

      if substitute_exists && setype.nil? && (substitute.nil? || substitute_exists == substitute)
        unless check_mode
          rc3, _, err3 = capture_semanage(
            Krikri::PluginHelpers::SefcontextCommands.delete_equal_command(target, substitute_exists, !reload))
          return semanage_failure(err3) unless rc3 == 0
        end
        changed = true
        if @diff_mode
          diff_text += Krikri::PluginHelpers::SefcontextCommands.delete_substitution_diff(target, substitute_exists)
        end
      end

      result_absent(changed, diff_text, target, ftype, setype, substitute_for_result, "absent")
    end

    private def result_present(changed : Bool, diff_text : String, target : String, ftype : String,
                               setype : String?, substitute : String?, state : String,
                               seuser : String?, serange : String?) : PluginResult
      res = PluginResult.new(changed: changed, failed: false)
      res.extra["seuser"] = seuser.nil? ? JSON::Any.new(nil) : JSON::Any.new(seuser)
      res.extra["serange"] = serange.nil? ? JSON::Any.new(nil) : JSON::Any.new(serange)
      res.extra["target"] = JSON::Any.new(target)
      res.extra["ftype"] = JSON::Any.new(ftype)
      res.extra["setype"] = setype.nil? ? JSON::Any.new(nil) : JSON::Any.new(setype)
      res.extra["substitute"] = substitute.nil? ? JSON::Any.new(nil) : JSON::Any.new(substitute)
      res.extra["state"] = JSON::Any.new(state)
      res.diff = prepared_diff(diff_text) unless diff_text.empty?
      res.key_order = ["changed", "seuser", "serange", "target", "ftype", "setype", "substitute", "state", "diff"]
      res
    end

    private def result_absent(changed : Bool, diff_text : String, target : String, ftype : String,
                              setype : String?, substitute : String?, state : String) : PluginResult
      res = PluginResult.new(changed: changed, failed: false)
      res.extra["target"] = JSON::Any.new(target)
      res.extra["ftype"] = JSON::Any.new(ftype)
      res.extra["setype"] = setype.nil? ? JSON::Any.new(nil) : JSON::Any.new(setype)
      res.extra["substitute"] = substitute.nil? ? JSON::Any.new(nil) : JSON::Any.new(substitute)
      res.extra["state"] = JSON::Any.new(state)
      res.diff = prepared_diff(diff_text) unless diff_text.empty?
      res.key_order = ["changed", "target", "ftype", "setype", "substitute", "state", "diff"]
      res
    end

    # The module catches any seobject error and fails with its Python
    # class name plus a trailing newline. The CLI's nonzero exit carries
    # only stderr, reported under the exception class libsemanage raises
    # for a failed policy commit.
    private def semanage_failure(stderr : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "RuntimeError: #{stderr.strip}\n")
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
      serange = parts.size > 3 ? parts[3..].join(':') : nil
      {parts[0], parts[1], parts[2], serange}
    end

    private def selinux_enabled_via_python(python : String?) : Bool?
      return nil unless python
      output = IO::Memory.new
      status = Process.run(python,
        ["-c", "import selinux; print(1 if selinux.is_selinux_enabled() else 0)"],
        output: output, error: Process::Redirect::Close)
      return nil unless status.success?
      case output.to_s.strip
      when "1" then true
      when "0" then false
      end
    end

    private def optional_str(key : String) : String?
      return nil if explicit_null_param?(key)
      @params[key]?
    end

    private def bool_param_raw(key : String) : JSON::Any
      if explicit_null_param?(key)
        JSON::Any.new(nil)
      elsif native = non_string_param(key)
        native
      else
        JSON::Any.new(@params[key])
      end
    end

    private def bool_value(key : String, default : Bool) : Bool
      if explicit_null_param?(key)
        return default
      end
      if native = non_string_param(key)
        case native.raw
        when Bool    then return native.as_bool
        when Int64   then return native.as_i64 != 0
        when Float64 then return native.as_f != 0.0
        end
      end
      raw = @params[key]?
      return default unless raw
      PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(raw.downcase.strip)
    end

    # AnsibleModule setup surface (live-verified against 2.21.6): error
    # selection follows ArgumentSpecValidator.validate()'s own order -
    # mutually exclusive, missing required, types (spec order), choices
    # (spec order), required_if, unsupported last.
    private def validate_arguments : PluginResult?
      if failure = PluginHelpers::AnsibleArgValidation.mutually_exclusive_failure(@params, MUTUALLY_EXCLUSIVE)
        return failure
      end

      return missing_required_error(["target"]) unless @params.has_key?("target")

      {"ignore_selinux_state", "reload"}.each do |param|
        next unless @params.has_key?(param)
        if msg = bool_param_error_msg(param, bool_param_raw(param))
          return PluginResult.new(changed: false, failed: true, msg: msg)
        end
      end

      if @params.has_key?("ftype")
        ftype = @params["ftype"]
        unless FTYPE_CHOICES.includes?(ftype)
          return choices_error("ftype", FTYPE_CHOICES, ftype)
        end
      end

      if @params.has_key?("state")
        state = @params["state"]
        unless ["absent", "present"].includes?(state)
          return choices_error("state", %w[absent present], state)
        end
      end

      state = @params["state"]? || "present"
      if state == "present" && !@params.has_key?("setype") && !@params.has_key?("substitute")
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
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::SefcontextPlugin.new(config)
plugin.run
