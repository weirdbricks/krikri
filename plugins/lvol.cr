#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/lvol_size"
require "../src/krikri/py_dump"

module Krikri
  # lvol plugin - creates, resizes, (de)activates or removes LVM logical
  # volumes, a native reimplementation of community.general.lvol (ansible-core's
  # ansible.builtin.lvol is the same module - it only ever lived in one
  # place, historically under ansible-core then community.general; this
  # repo registers one binary under both FQCNs, same shape as the
  # mysql_db/mariadb_db dual-namespace registrations).
  #
  # Implemented against community.general 12.5.0's lvol.py main(), following
  # its control flow command for command:
  #   - get_lvm_version() runs `lvm version` before anything else and gates
  #     the --yes flag on >= 2.2.99
  #   - vgs/lvs discovery of the VG and LV state (same -o field lists,
  #     same --separator ";" parsing and Python-shape crashes on bad rows)
  #   - create via lvcreate, resize via lvextend/lvreduce (+ --resizefs),
  #     remove via lvremove (force: true required), (de)activate via
  #     lvchange -ay/-an
  #   - size grammar [+-]N[unit] and [+-]N%VG|PVS|FREE|ORIGIN, including
  #     the Ansible module's round-down-to-extent and "more than an extent
  #     too large" shrink semantics
  #   - thin pools (-T), thin volumes (-V onto an existing pool) and
  #     snapshots (-s -n)
  #   - check mode mirrors the module's `--test` commands (and its lvchange
  #     tail, which upstream runs without --test even in check mode)
  class LvolPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Real lvol.py's own argument_spec (community.general, declaration
    # order) - drives the module-setup validation below exactly the way
    # AnsibleModule does.
    private LVOL_SPEC = {
      "vg"       => [] of String,
      "lv"       => [] of String,
      "size"     => [] of String,
      "opts"     => [] of String,
      "state"    => [] of String,
      "force"    => [] of String,
      "shrink"   => [] of String,
      "active"   => [] of String,
      "snapshot" => [] of String,
      "pvs"      => [] of String,
      "resizefs" => [] of String,
      "thinpool" => [] of String,
    }

    private LVOL_STATES = %w[absent present]

    # lvol.py sets module.run_command_environ_update = LVOL_ENV_VARS, which
    # overrides the task environment for every child command it spawns.
    private LVOL_ENV = {
      "LANG"        => "C",
      "LC_ALL"      => "C",
      "LC_MESSAGES" => "C",
      "LC_CTYPE"    => "C",
    }

    private LVOL_LV_KEY_ORDER       = %w[changed vg lv size]
    private LVOL_FAIL_KEY_ORDER     = %w[rc err failed msg changed exception]
    private LVOL_FAIL_OUT_KEY_ORDER = %w[rc err out failed msg changed exception]

    private alias VgInfo = NamedTuple(name: String, size: Float64, free: Float64, ext_size: Float64)
    private alias LvInfo = NamedTuple(name: String, size: Float64, active: Bool, thinpool: Bool, thinvol: Bool)
    private alias ResizeOutcome = NamedTuple(
      changed_flag: Bool, failed: Bool, msg: String,
      rc: Int32?, err: String?, out: String?, early: Symbol?)

    def execute : PluginResult
      # AnsibleModule setup validation, in real Ansible's ArgumentSpecValidator
      # error order: unsupported params, required arguments, type checks in
      # argument_spec order, choices, then required_one_of.
      unsupported = unsupported_param_keys(@params, LVOL_SPEC)
      unless unsupported.empty?
        return unsupported_params_error(
          @params["_module_name"]? || "community.general.lvol",
          unsupported, LVOL_SPEC,
        )
      end

      return missing_required_error(["vg"]) unless @params.has_key?("vg")

      # Type checks in argument_spec order for the options that can fail:
      # force, shrink, active (bool), pvs (list), resizefs (bool). A null
      # value on a defaulted option is type-checked too, so force: null
      # fails with NoneType wording instead of falling through to false.
      if err = validate_bool_param("force")
        return err
      end
      if err = validate_bool_param("shrink")
        return err
      end
      if err = validate_bool_param("active")
        return err
      end
      if err = validate_pvs_param
        return err
      end
      if err = validate_bool_param("resizefs")
        return err
      end

      # state has type str + choices; check_type_str turns an explicit null
      # into "" but leaves a missing key to its "present" default.
      state = if @params.has_key?("state")
                explicit_null_param?("state") ? "" : @params["state"]
              else
                "present"
              end
      unless LVOL_STATES.includes?(state)
        return choices_error("state", LVOL_STATES, state)
      end

      # check_required_one_of tests parameter KEY presence, so an explicit
      # lv: null/lv: "" still satisfies it (real later crashes on the null).
      unless @params.has_key?("lv") || @params.has_key?("thinpool")
        return required_one_of_error(["lv", "thinpool"])
      end

      # Real main() starts with get_lvm_version() -> get_bin_path("lvm",
      # required=True) and `lvm version`, before reading size/opts/pvs.
      lvm_path = find_required_binary("lvm") || return failed(missing_executable_message("lvm"))
      version_result = run_tool([lvm_path, "version"])
      if version_result[:exit_code] != 0
        return failed("Failed to get LVM version number")
      end
      lvm_version = parse_lvm_version(version_result[:stdout]) || return failed("Failed to get LVM version number")
      yesopt = lvm_version >= 2_002_099 ? ["--yes"] : [] of String

      vg = @params["vg"]? || ""
      lv = null_aware_param("lv")
      thinpool = null_aware_param("thinpool")
      snapshot = null_aware_param("snapshot")
      size = null_aware_param("size")
      opts_raw = null_aware_param("opts") || ""

      opts, opts_error = shlex_split(opts_raw)
      return PluginResult.module_crash(opts_error) if opts_error

      parsed_size, size_error = PluginHelpers::LvolSize.parse(size)
      if size_error
        return size_error.crash ? PluginResult.module_crash(size_error.msg) : failed(size_error.msg)
      end

      if (whole = parsed_size.try(&.whole)) && whole == "ORIGIN" && snapshot.nil?
        return failed("Percentage of ORIGIN supported only for snapshot volumes")
      end

      pvs = pvs_values
      force = param_bool("force", default: false)
      shrink = param_bool("shrink", default: true)
      active = param_bool("active", default: true)
      resizefs = param_bool("resizefs", default: false)
      check_mode = true?(@params["_ansible_check_mode"]?)
      test_opt = check_mode ? ["--test"] : [] of String

      # Get information on volume group requested
      vgs_path = find_required_binary("vgs") || return failed(missing_executable_message("vgs"))
      units = (parsed_size.try(&.units_flag) || "m").downcase
      vgs_result = run_tool([
        vgs_path, "--noheadings", "--nosuffix", "-o", "vg_name,size,free,vg_extent_size",
        "--units", units, "--separator", ";", vg,
      ])
      return absent_vg_result(vg, state, vgs_result) if vgs_result[:exit_code] != 0

      vgs_list, vgs_parse_error = parse_vgs(vgs_result[:stdout])
      return PluginResult.module_crash(vgs_parse_error) if vgs_parse_error
      return PluginResult.module_crash("list index out of range") if vgs_list.empty?
      this_vg = vgs_list[0]

      # Get information on logical volume requested
      lvs_path = find_required_binary("lvs") || return failed(missing_executable_message("lvs"))
      lvs_result = run_tool([
        lvs_path, "-a", "--noheadings", "--nosuffix", "-o", "lv_name,size,lv_attr",
        "--units", units, "--separator", ";", vg,
      ])
      return absent_vg_result(vg, state, lvs_result) if lvs_result[:exit_code] != 0

      lvs, lvs_parse_error = parse_lvs(lvs_result[:stdout])
      return PluginResult.module_crash(lvs_parse_error) if lvs_parse_error

      # Snapshot / thin-pool preconditions, mirroring Python truthiness for
      # snapshot/thinpool and the loop's first matching origin.
      check_lv : String?
      if py_truthy(snapshot)
        origin = lvs.find { |test_lv| test_lv[:name] == lv || test_lv[:name] == thinpool }
        if origin.nil?
          return failed("Snapshot origin LV #{py_str(lv)} does not exist in volume group #{vg}.")
        elsif !origin[:thinpool] && !py_truthy(thinpool)
          # plain origin - fine
        else
          return failed("Snapshots of thin pool LVs are not supported.")
        end
        check_lv = snapshot
      elsif py_truthy(thinpool)
        if py_truthy(lv)
          unless lvs.any? { |test_lv| test_lv[:name] == thinpool }
            return failed("Thin pool LV #{thinpool} does not exist in volume group #{vg}.")
          end
          check_lv = lv
        else
          check_lv = thinpool
        end
      else
        check_lv = lv
      end

      # lvol.py calls check_lv.rsplit("/", 1) inside the lvs loop, so a
      # null lv with no thinpool/snapshot crashes only when there is at
      # least one lvs row to iterate over.
      this_lv : LvInfo? = nil
      if check_lv.nil?
        return PluginResult.module_crash("'NoneType' object has no attribute 'rsplit'") unless lvs.empty?
      else
        check_lv_last = python_rsplit_last(check_lv)
        this_lv = lvs.find { |test_lv| test_lv[:name] == check_lv || test_lv[:name] == check_lv_last }
      end

      changed = false

      if this_lv.nil?
        if state == "present"
          if (op = parsed_size.try(&.operator))
            whole = parsed_size.try(&.whole)
            if op == "-" || !["VG", "PVS", "FREE", "ORIGIN", nil].includes?(whole)
              return failed("Bad size specification of '#{op}#{parsed_size.not_nil!.stripped}' for creating LV")
            end
          end

          size_truthy = py_truthy(size)
          if (py_truthy(lv) || py_truthy(thinpool)) && !size_truthy
            # A snapshot of a thin volume is allowed without a size.
            allowed_thin_snapshot = lvs.any? do |test_lv|
              test_lv[:name] == lv && test_lv[:thinvol] && py_truthy(snapshot)
            end
            return failed("No size given.") unless allowed_thin_snapshot
          end

          lvcreate_path = find_required_binary("lvcreate") || return failed(missing_executable_message("lvcreate"))
          cmd = [lvcreate_path] + test_opt + yesopt
          size_opt = parsed_size.try(&.opt) || "L"
          size_unit = parsed_size.try(&.value_unit) || "m"
          size_value = parsed_size ? parsed_size.value : py_str(size)

          if !snapshot.nil?
            if size_truthy
              cmd << "-#{size_opt}"
              cmd << "#{size_value}#{size_unit}"
            end
            cmd += ["-s", "-n", snapshot]
            cmd += opts
            cmd << "#{vg}/#{py_str(lv)}"
          elsif py_truthy(thinpool)
            if py_truthy(lv)
              if size_opt == "l"
                return failed("Thin volume sizing with percentage not supported.")
              end
              size_opt = "V"
              cmd += ["-n", lv.not_nil!]
            end
            cmd << "-#{size_opt}"
            cmd << "#{size_value}#{size_unit}"
            cmd += opts
            cmd += ["-T", "#{vg}/#{thinpool}"]
          else
            # run_command drops a None argument, so a null lv leaves -n with
            # nothing after it; an empty string lv is kept as an empty arg.
            cmd << "-n"
            cmd << lv if lv
            cmd << "-#{size_opt}"
            cmd << "#{size_value}#{size_unit}"
            cmd += opts
            cmd << vg
            cmd += pvs
          end

          create_result = run_tool(cmd)
          if create_result[:exit_code] == 0
            changed = true
          else
            return PluginResult.new(changed: false, failed: true,
              msg: "Creating logical volume '#{py_str(lv)}' failed",
              rc: create_result[:exit_code], err: create_result[:stderr],
              key_order: LVOL_FAIL_KEY_ORDER)
          end
        end
      elsif state == "absent"
        return failed("Sorry, no removal of logical volume #{this_lv[:name]} without force=true.") unless force

        lvremove_path = find_required_binary("lvremove") || return failed(missing_executable_message("lvremove"))
        remove_result = run_tool([lvremove_path] + test_opt + ["--force", "#{vg}/#{this_lv[:name]}"])
        if remove_result[:exit_code] == 0
          return PluginResult.new(changed: true, failed: false, key_order: %w[changed])
        end
        return PluginResult.new(changed: false, failed: true,
          msg: "Failed to remove logical volume #{py_str(lv)}",
          rc: remove_result[:exit_code], err: remove_result[:stderr],
          key_order: LVOL_FAIL_KEY_ORDER)
      elsif !py_truthy(size)
        # no size change requested; fall through to activation handling
      elsif parsed_size.try(&.opt) == "l"
        if this_vg[:ext_size] == 0.0
          return PluginResult.module_crash("float modulo by zero")
        end
        resized = resize_percent(vg, this_vg, this_lv, lv, parsed_size.not_nil!, pvs,
          force, shrink, resizefs, check_mode)
        if (handled = finish_resize(resized, vg, this_lv))
          return handled
        end
        changed = true if resized[:changed_flag]
      else
        resized = resize_absolute(vg, this_lv, lv, parsed_size.not_nil!, pvs,
          force, shrink, resizefs, check_mode)
        if (handled = finish_resize(resized, vg, this_lv))
          return handled
        end
        changed = true if resized[:changed_flag]
      end

      if this_lv
        # Real lvol.py runs lvchange without --test even in check mode.
        lvchange_path = find_required_binary("lvchange") || return failed(missing_executable_message("lvchange"))
        lvchange_flag = active ? "-ay" : "-an"
        change_result = run_tool([lvchange_path, lvchange_flag, "#{vg}/#{this_lv[:name]}"])
        if change_result[:exit_code] != 0
          return PluginResult.new(changed: false, failed: true,
            msg: "Failed to #{active ? "activate" : "deactivate"} logical volume #{py_str(lv)}",
            rc: change_result[:exit_code], err: change_result[:stderr],
            key_order: LVOL_FAIL_KEY_ORDER)
        end
        changed = ((this_lv[:active] != active) || changed)
        PluginResult.new(changed: changed, failed: false,
          vg: vg, lv: this_lv[:name], size: this_lv[:size],
          key_order: LVOL_LV_KEY_ORDER)
      else
        # Ansible's create-path exit is exit_json(changed=changed, msg=msg)
        # with the empty msg variable passed explicitly.
        PluginResult.new(changed: changed, failed: false, msg: "",
          include_empty_msg: true, key_order: %w[changed msg])
      end
    end

    private def finish_resize(resized : ResizeOutcome, _vg : String, this_lv : LvInfo) : PluginResult?
      if resized[:failed]
        if (rc = resized[:rc])
          if (out_val = resized[:out])
            return PluginResult.new(changed: false, failed: true,
              msg: resized[:msg], rc: rc, err: resized[:err], out: out_val,
              key_order: LVOL_FAIL_OUT_KEY_ORDER)
          end
          return PluginResult.new(changed: false, failed: true,
            msg: resized[:msg], rc: rc, err: resized[:err],
            key_order: LVOL_FAIL_KEY_ORDER)
        end
        return failed(resized[:msg])
      end
      case resized[:early]
      when :matches
        return PluginResult.new(changed: false, failed: false,
          vg: _vg, lv: this_lv[:name], size: this_lv[:size],
          key_order: LVOL_LV_KEY_ORDER)
      when :not_larger
        return PluginResult.new(changed: false, failed: false,
          vg: _vg, lv: this_lv[:name], size: this_lv[:size],
          msg: "Original size is larger than requested size",
          err: resized[:err],
          key_order: %w[changed vg lv size msg err])
      end
      nil
    end

    # The two resize branches of real main(), split the same way: percent
    # computes size_requested from vgs/lvs values, absolute compares float(size).
    private def resize_percent(
      vg : String, vg_info : VgInfo, this_lv : LvInfo, lv : String?,
      parsed : PluginHelpers::LvolSize::Parsed, pvs : Array(String),
      force : Bool, shrink : Bool, resizefs : Bool, check_mode : Bool,
    ) : ResizeOutcome
      lv_path = "#{vg}/#{this_lv[:name]}"
      size_percent = parsed.percent.not_nil!
      size_requested = if parsed.whole == "VG" || parsed.whole == "PVS"
                         size_percent * vg_info[:size] / 100.0
                       else
                         size_percent * vg_info[:free] / 100.0
                       end
      case parsed.operator
      when "+"
        size_requested += this_lv[:size]
      when "-"
        size_requested = this_lv[:size] - size_requested
      end
      # Python's % keeps the divisor's sign; Crystal's Float64#% is fmod.
      ext_size = vg_info[:ext_size]
      rem = size_requested % ext_size
      rem += ext_size if rem != 0 && (rem < 0) != (ext_size < 0)
      size_requested -= rem

      tool_path : String? = nil
      args_prefix = [] of String
      if this_lv[:size] < size_requested
        size_free = vg_info[:free]
        if size_free > 0 && size_free >= (size_requested - this_lv[:size])
          tool_path = find_required_binary("lvextend")
          return missing_binary_outcome("lvextend") unless tool_path
        else
          required = size_requested - this_lv[:size]
          return failed_outcome(
            "Logical Volume #{this_lv[:name]} could not be extended. Not enough free space left " \
            "(#{PyDump.py_float_str(required)}m required / #{PyDump.py_float_str(size_free)}m available)")
        end
      elsif shrink && this_lv[:size] > size_requested + vg_info[:ext_size]
        if size_requested < 1
          return failed_outcome("Sorry, no shrinking of #{this_lv[:name]} to 0 permitted.")
        elsif !force
          return failed_outcome("Sorry, no shrinking of #{this_lv[:name]} without force=true")
        else
          tool_path = find_required_binary("lvreduce")
          return missing_binary_outcome("lvreduce") unless tool_path
          args_prefix << "--force"
        end
      end

      return ResizeOutcome.new(changed_flag: false, failed: false, msg: "",
        rc: nil, err: nil, out: nil, early: nil) unless tool_path

      args = [tool_path]
      args += args_prefix
      args << "--resizefs" if resizefs
      args += ["--test"] if check_mode
      args << "-#{parsed.opt}"
      size_arg = "#{parsed.operator}#{parsed.value}#{parsed.value_unit}"
      args << size_arg
      args << lv_path
      args += pvs

      run_resize_command(args, this_lv, lv, parsed)
    end

    private def resize_absolute(
      vg : String, this_lv : LvInfo, lv : String?,
      parsed : PluginHelpers::LvolSize::Parsed, pvs : Array(String),
      force : Bool, shrink : Bool, resizefs : Bool, check_mode : Bool,
    ) : ResizeOutcome
      lv_path = "#{vg}/#{this_lv[:name]}"
      size_val = parsed.numeric.not_nil!

      tool_path : String? = nil
      args_prefix = [] of String
      if size_val > this_lv[:size] || parsed.operator == "+"
        tool_path = find_required_binary("lvextend")
        return missing_binary_outcome("lvextend") unless tool_path
      elsif (shrink && size_val < this_lv[:size]) || parsed.operator == "-"
        if size_val == 0
          return failed_outcome("Sorry, no shrinking of #{this_lv[:name]} to 0 permitted.")
        end
        unless force
          return failed_outcome("Sorry, no shrinking of #{this_lv[:name]} without force=true.")
        end
        tool_path = find_required_binary("lvreduce")
        return missing_binary_outcome("lvreduce") unless tool_path
        args_prefix << "--force"
      end

      return ResizeOutcome.new(changed_flag: false, failed: false, msg: "",
        rc: nil, err: nil, out: nil, early: nil) unless tool_path

      args = [tool_path]
      args += args_prefix
      args << "--resizefs" if resizefs
      args += ["--test"] if check_mode
      args << "-#{parsed.opt}"
      args << "#{parsed.operator}#{parsed.value}#{parsed.value_unit}"
      args << lv_path
      args += pvs

      run_resize_command(args, this_lv, lv, parsed)
    end

    private def run_resize_command(args : Array(String), this_lv : LvInfo, lv_param : String?,
                                   parsed : PluginHelpers::LvolSize::Parsed) : ResizeOutcome
      result = run_tool(args)
      out = result[:stdout]
      err = result[:stderr]
      unable = "Unable to resize #{py_str(lv_param)} to #{parsed.value}#{parsed.value_unit}"

      if out.includes?("Reached maximum COW size")
        {changed_flag: false, failed: true, msg: unable,
         rc: result[:exit_code], err: err, out: out, early: nil}
      elsif result[:exit_code] == 0
        {changed_flag: true, failed: false, msg: "",
         rc: nil, err: nil, out: nil, early: nil}
      elsif out.includes?("matches existing size") || err.includes?("matches existing size")
        {changed_flag: false, failed: false, msg: "",
         rc: nil, err: nil, out: nil, early: :matches}
      elsif out.includes?("not larger than existing size") || err.includes?("not larger than existing size")
        {changed_flag: false, failed: false, msg: "Original size is larger than requested size",
         rc: result[:exit_code], err: err, out: nil, early: :not_larger}
      else
        {changed_flag: false, failed: true, msg: unable,
         rc: result[:exit_code], err: err, out: nil, early: nil}
      end
    end

    private def failed_outcome(msg : String) : ResizeOutcome
      {changed_flag: false, failed: true, msg: msg,
       rc: nil, err: nil, out: nil, early: nil}
    end

    private def missing_binary_outcome(name : String) : ResizeOutcome
      failed_outcome(missing_executable_message(name))
    end

    private def parse_lvm_version(stdout : String) : Int64?
      if match = /LVM version:\s+(\d+)\.(\d+)\.(\d+).*(\d{4}-\d{2}-\d{2})/.match(stdout)
        major = match[1].to_i64
        minor = match[2].to_i64
        patch = match[3].to_i64
        major * 1_000_000_i64 + minor * 1000_i64 + patch
      end
    end

    private def validate_bool_param(name : String) : PluginResult?
      return bool_none_type_error(name) if explicit_null_param?(name)
      raw = @params[name]?
      return nil if raw.nil?
      native = non_string_param(name)

      case native.try(&.raw)
      when Bool
        return nil
      when Int64
        return nil if native.not_nil!.as_i64.in?({0_i64, 1_i64})
        return bool_type_failure(name, "int", PluginHelpers::BoolConversion.detail(raw))
      when Float64
        value = native.not_nil!.as_f
        return nil if value == 0.0 || value == 1.0
        return bool_type_failure(name, "float", PluginHelpers::BoolConversion.detail(raw))
      when Array
        return bool_type_failure(name, "list", "<class 'list'> cannot be converted to a bool")
      when Hash
        return bool_type_failure(name, "dict", "<class 'dict'> cannot be converted to a bool")
      end

      return nil if bool_convertible?(raw)
      bool_type_failure(name, "str", PluginHelpers::BoolConversion.detail(raw))
    end

    private def bool_type_failure(name : String, type_name : String, detail : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::BoolConversion.error(name, type_name, detail))
    end

    private def validate_pvs_param : PluginResult?
      native = non_string_param("pvs")
      return nil unless native && native.raw.is_a?(Hash)
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'pvs' is of type dict and we were unable to convert to list: " \
             "<class 'dict'> cannot be converted to a list")
    end

    private def param_bool(name : String, default : Bool) : Bool
      return default unless @params.has_key?(name)
      return default if explicit_null_param?(name)
      if native = non_string_param(name)
        case raw = native.raw
        when Bool    then return raw
        when Int64   then return raw != 0
        when Float64 then return raw != 0.0
        end
      end
      true?(@params[name]?, default: default)
    end

    private def null_aware_param(key : String) : String?
      return nil unless @params.has_key?(key)
      return nil if explicit_null_param?(key)
      @params[key]
    end

    private def py_truthy(value : String?) : Bool
      !value.nil? && !value.empty?
    end

    private def py_str(value : String?) : String
      value.nil? ? "None" : value
    end

    private def python_rsplit_last(value : String) : String
      if idx = value.rindex('/')
        value[(idx + 1)..]
      else
        value
      end
    end

    private def pvs_values : Array(String)
      return [] of String unless @params.has_key?("pvs")
      return [] of String if explicit_null_param?("pvs")

      if members = non_string_member_list("pvs")
        return members.map { |member| py_str_json(member) }
      end

      if native = non_string_param("pvs")
        case raw = native.raw
        when Array
          return raw.map { |member| py_str_json(member) }
        when Hash, Nil
          return [] of String
        else
          return [Krikri.non_string_param_text(native)]
        end
      end

      raw = @params["pvs"]? || ""
      if raw.starts_with?('[')
        if parsed = (JSON.parse(raw) rescue nil)
          if list = parsed.as_a?
            return list.map { |member| py_str_json(member) }
          end
        end
      end
      raw.split(',')
    end

    private def py_str_json(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then ""
      when String  then raw
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then PyDump.py_float_str(raw)
      else              value.to_s
      end
    end

    private def parse_vgs(data : String) : {Array(VgInfo), String?}
      vgs = [] of VgInfo
      PluginHelpers::AnsibleSplitlines.split(data).each do |line|
        parts = line.strip.split(';')
        name = parts[0]
        return {vgs, "list index out of range"} if parts.size < 2
        size = PluginHelpers::LvolSize.python_float(parts[1])
        return {vgs, "could not convert string to float: '#{parts[1]}'"} unless size
        return {vgs, "list index out of range"} if parts.size < 3
        free = PluginHelpers::LvolSize.python_float(parts[2])
        return {vgs, "could not convert string to float: '#{parts[2]}'"} unless free
        return {vgs, "list index out of range"} if parts.size < 4
        ext_size = PluginHelpers::LvolSize.python_float(parts[3])
        return {vgs, "could not convert string to float: '#{parts[3]}'"} unless ext_size
        vgs << {name: name, size: size, free: free, ext_size: ext_size}
      end
      {vgs, nil}
    end

    private def parse_lvs(data : String) : {Array(LvInfo), String?}
      lvs = [] of LvInfo
      PluginHelpers::AnsibleSplitlines.split(data).each do |line|
        parts = line.strip.split(';')
        name = parts[0].delete("[]")
        return {lvs, "list index out of range"} if parts.size < 2
        size = PluginHelpers::LvolSize.python_float(parts[1])
        return {lvs, "could not convert string to float: '#{parts[1]}'"} unless size
        return {lvs, "list index out of range"} if parts.size < 3
        attr = parts[2]
        return {lvs, "string index out of range"} if attr.size < 5
        lvs << {name: name, size: size,
                active: attr[4] == 'a',
                thinpool: attr[0] == 't',
                thinvol: attr[0] == 'V'}
      end
      {lvs, nil}
    end

    # Python shlex.split (posix, no comments): quotes group, backslash
    # escapes outside single quotes, and malformed quoting raises the same
    # ValueError text lvol.py turns into a module crash.
    private def shlex_split(input : String) : {Array(String), String?}
      tokens = [] of String
      token = String::Builder.new
      in_token = false
      state = :none
      chars = input.chars
      i = 0
      while i < chars.size
        c = chars[i]
        case state
        when :none
          if c == ' ' || c == '\t' || c == '\r' || c == '\n'
            if in_token
              tokens << token.to_s
              token = String::Builder.new
              in_token = false
            end
          elsif c == '\''
            state = :single
            in_token = true
          elsif c == '"'
            state = :double
            in_token = true
          elsif c == '\\'
            i += 1
            return {tokens, "No escaped character"} if i >= chars.size
            token << chars[i]
            in_token = true
          else
            token << c
            in_token = true
          end
        when :single
          if c == '\''
            state = :none
          else
            token << c
          end
        when :double
          if c == '"'
            state = :none
          elsif c == '\\'
            i += 1
            if i >= chars.size
              token << '\\'
            else
              nxt = chars[i]
              if nxt == '"' || nxt == '\\'
                token << nxt
              else
                token << '\\'
                token << nxt
              end
            end
          else
            token << c
          end
        end
        i += 1
      end
      return {tokens, "No closing quotation"} if state != :none
      tokens << token.to_s if in_token
      {tokens, nil}
    end

    private def run_tool(args : Array(String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      command = args.map { |arg| shell_quote(arg) }.join(' ')
      remote_exec(command, extra_env: LVOL_ENV)
    end

    private def absent_vg_result(vg : String, state : String, probe : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      if state == "absent"
        # Real lvol.py's absent branch exits ok with stdout set (and no msg).
        PluginResult.new(changed: false, failed: false,
          stdout: "Volume group #{vg} does not exist.",
          key_order: %w[changed stdout])
      else
        PluginResult.new(changed: false, failed: true,
          msg: "Volume group #{vg} does not exist.",
          rc: probe[:exit_code], err: probe[:stderr],
          key_order: LVOL_FAIL_KEY_ORDER)
      end
    end

    private def failed(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def shell_quote(s : String) : String
      "'" + s.gsub("'", "'\\''") + "'"
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::LvolPlugin.new(config)
plugin.run
