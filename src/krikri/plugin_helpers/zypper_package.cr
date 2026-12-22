require "json"
require "../base_plugin"
require "../param_sentinels"
require "./ansible_arg_validation"
require "./bool_conversion"
require "./get_bin_path"
require "./internal_params"

module Krikri
  module PluginHelpers
    # community.general.zypper's argument validation and pre-probe surface,
    # shared by plugins/zypper.cr (the module itself) and plugins/package.cr
    # (the package action plugin forwards its args to the same zypper
    # module when zypper is the backend). Everything here runs before the
    # module would execute a zypper command, so it is verifiable without a
    # SUSE host or a real zypper binary.
    module ZypperPackage
      include AnsibleArgValidation

      # community.general.zypper 12.5.0's argument_spec, name => aliases,
      # in declaration order.
      SPEC = {
        "name"                  => %w[pkg],
        "state"                 => %w[],
        "type"                  => %w[],
        "extra_args_precommand" => %w[],
        "disable_gpg_check"     => %w[],
        "auto_import_keys"      => %w[],
        "disable_recommends"    => %w[],
        "force"                 => %w[],
        "force_resolution"      => %w[],
        "update_cache"          => %w[refresh],
        "oldpackage"            => %w[],
        "extra_args"            => %w[],
        "allow_vendor_change"   => %w[],
        "replacefiles"          => %w[],
        "clean_deps"            => %w[],
        "simple_errors"         => %w[],
        "quiet"                 => %w[],
        "skip_post_errors"      => %w[],
      }

      STATE_CHOICES = %w[absent installed latest present removed dist-upgrade]
      TYPE_CHOICES  = %w[package patch pattern product srcpackage application]

      BOOL_PARAMS = %w[disable_gpg_check auto_import_keys disable_recommends force
        force_resolution update_cache oldpackage allow_vendor_change
        replacefiles clean_deps simple_errors quiet skip_post_errors]

      BOOL_ALIASES = {"refresh" => "update_cache"}

      # main()'s exit_json(name=..., state=..., update_cache=..., **retvals)
      # inserts name/state/update_cache first, then retvals' rc/changed -
      # the raw module wire order (ResultShape moves the changed/failed/rc
      # lead keys front when the result is registered).
      SUCCESS_KEY_ORDER = %w[name state update_cache rc changed]

      def execute_zypper_package(module_name : String, ignored_keys : Array(String),
                                 post_probe_msg : String?) : PluginResult
        # Compute alias warnings BEFORE resolve_param_aliases! adds the
        # canonical key beside an alias-only spelling: "pkg: foo" alone is
        # not both-spelled and must not warn.
        warnings = zypper_alias_warnings
        if error = validate_zypper_arguments(module_name, ignored_keys)
          return attach_zypper_alias_warnings(error, warnings)
        end

        names = zypper_requested_names
        state = zypper_state
        check_mode = true?(@params["_ansible_check_mode"]?)

        if zypper_update_cache? && !check_mode
          if error = zypper_probe
            return attach_zypper_alias_warnings(error, warnings)
          end
        end

        attach_zypper_alias_warnings(zypper_dispatch(names, state, post_probe_msg), warnings)
      end

      private def zypper_alias_warnings : Array(String)
        warnings = [] of String
        warnings << "Both option name and its alias pkg are set." if @params.has_key?("name") && @params.has_key?("pkg")
        if @params.has_key?("update_cache") && @params.has_key?("refresh")
          warnings << "Both option update_cache and its alias refresh are set."
        end
        warnings
      end

      private def attach_zypper_alias_warnings(result : PluginResult, warnings : Array(String)) : PluginResult
        return result if warnings.empty?
        existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
        texts = existing.map { |entry| entry.as_s? || entry.to_s }
        warnings.each { |warning| texts << warning unless texts.includes?(warning) }
        result.extra["warnings"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
        result
      end

      private def validate_zypper_arguments(module_name : String, ignored_keys : Array(String)) : PluginResult?
        resolve_param_aliases!(SPEC)

        unless @params.has_key?("name")
          return PluginResult.new(changed: false, failed: true,
            msg: "missing required arguments: name")
        end

        if error = name_type_error
          return error
        end

        if error = zypper_bool_validation_error
          return error
        end

        if error = choice_error("state", STATE_CHOICES)
          return error
        end
        if error = choice_error("type", TYPE_CHOICES)
          return error
        end

        unsupported = unsupported_param_keys(@params, SPEC).reject { |key| ignored_keys.includes?(key) }
        unless unsupported.empty?
          return unsupported_params_error(module_name, unsupported, SPEC)
        end

        nil
      end

      # The zypper bool check reads the raw wire itself rather than
      # BasePlugin#validate_bool_params! because PackagePlugin overrides
      # bool_params/bool_params_none_default for its apt+dnf union, which
      # must not bleed into the zypper argspec when package dispatches here.
      private def zypper_bool_validation_error : PluginResult?
        raw_params = @config["params"]?.try(&.as_h?)
        return nil unless raw_params
        BOOL_PARAMS.each do |canonical|
          alias_key = BOOL_ALIASES.each_key.find { |name| BOOL_ALIASES[name] == canonical && raw_params.has_key?(name) }
          key = alias_key || (raw_params.has_key?(canonical) ? canonical : nil)
          next unless key
          raw = raw_params[key]
          if (text = raw.as_s?) && (native = Krikri.non_string_scalar(text))
            raw = native
          end
          if msg = zypper_bool_param_error(canonical, raw)
            return PluginResult.new(changed: false, failed: true, msg: msg)
          end
        end
        nil
      end

      private def zypper_bool_param_error(canonical : String, raw : JSON::Any) : String?
        if raw.raw.nil? || raw.as_s? == NONE_SENTINEL
          return "argument '#{canonical}' is of type NoneType and we were unable to convert to bool: " \
                 "<class 'NoneType'> cannot be converted to a bool"
        end
        detail = bool_violation_detail(raw) || return nil
        type_name = case raw.raw
                    when Bool                    then "bool"
                    when String                  then "str"
                    when Int64, Int32            then "int"
                    when Float64                 then "float"
                    when Array(JSON::Any)        then "list"
                    when Hash(String, JSON::Any) then "dict"
                    else                              "str"
                    end
        PluginHelpers::BoolConversion.error(canonical, type_name, detail)
      end

      private def name_type_error : PluginResult?
        if explicit_null_param?("name")
          return PluginResult.new(changed: false, failed: true,
            msg: "argument 'name' is of type NoneType and we were unable to convert to list: " \
                 "<class 'NoneType'> cannot be converted to a list")
        end
        native = non_string_param("name")
        return nil unless native
        if native.raw.is_a?(Hash)
          return PluginResult.new(changed: false, failed: true,
            msg: "argument 'name' is of type dict and we were unable to convert to list: " \
                 "<class 'dict'> cannot be converted to a list")
        end
        nil
      end

      private def choice_error(param : String, allowed : Array(String)) : PluginResult?
        return nil unless @params.has_key?(param)
        return choices_error(param, allowed, "") if explicit_null_param?(param)
        if native = non_string_param(param)
          case native.raw
          when Hash, Array
            return choices_error(param, allowed, python_repr(native))
          when Bool, Int64, Float64
            text = Krikri.python_str_scalar(native)
            return choices_error(param, allowed, text) unless allowed.includes?(text)
            return nil
          else
            return nil
          end
        end
        value = @params[param]?
        return nil unless value
        return nil if allowed.includes?(value)
        choices_error(param, allowed, value)
      end

      private def zypper_state : String
        @params["state"]? || "present"
      end

      private def python_repr(value : JSON::Any) : String
        case raw = value.raw
        when Nil            then "None"
        when Bool           then raw ? "True" : "False"
        when Int64, Float64 then raw.to_s
        when String         then python_repr_string(raw)
        when Array          then "[" + value.as_a.map { |item| python_repr(item) }.join(", ") + "]"
        when Hash           then "{" + value.as_h.map { |key, item| "#{python_repr_string(key)}: #{python_repr(item)}" }.join(", ") + "}"
        else                     raw.to_s
        end
      end

      private def python_repr_string(raw : String) : String
        quote = raw.includes?('\'') && !raw.includes?('"') ? "\"" : "'"
        escaped = String.build do |io|
          raw.each_char do |char|
            case char
            when '\\'     then io << "\\\\"
            when '\n'     then io << "\\n"
            when '\r'     then io << "\\r"
            when '\t'     then io << "\\t"
            when quote[0] then io << '\\' << char
            else
              if char.ord < 0x20 || char.ord == 0x7f
                io << "\\x" << char.ord.to_s(16).rjust(2, '0')
              else
                io << char
              end
            end
          end
        end
        "#{quote}#{escaped}#{quote}"
      end

      private def zypper_dispatch(names : Array(String), state : String, post_probe_msg : String?) : PluginResult
        return zypper_update_all(names, state, post_probe_msg) if zypper_update_all?(names, state)
        return zypper_dist_upgrade_refusal if state == "dist-upgrade"

        packages, urls = split_names(names, remove: zypper_absent?(state))
        return zypper_absent_result(packages, urls, names, state, post_probe_msg) if zypper_absent?(state)

        zypper_present_result(packages, urls, names, state, post_probe_msg)
      end

      private def zypper_absent?(state : String) : Bool
        state == "absent" || state == "removed"
      end

      private def zypper_update_cache? : Bool
        true?(@params["update_cache"]? || @params["refresh"]?)
      end

      private def zypper_update_all?(names : Array(String), state : String) : Bool
        names == ["*"] && (state == "latest" || state == "dist-upgrade")
      end

      private def zypper_update_all(names : Array(String), state : String, post_probe_msg : String?) : PluginResult
        zypper_probe || zypper_post_probe_result(names, state, post_probe_msg)
      end

      private def zypper_dist_upgrade_refusal : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: "Can not dist-upgrade specific packages.")
      end

      private def zypper_absent_result(packages : Array(String), urls : Array(String), names : Array(String),
                                       state : String, post_probe_msg : String?) : PluginResult
        if packages.any?(&.starts_with?('+'))
          return PluginResult.new(changed: false, failed: true,
            msg: "Can not combine '+' prefix with state=remove/absent.")
        end
        return PluginResult.new(changed: false, failed: true, msg: "Can not remove via URL.") unless urls.empty?
        if @params["type"]? == "patch"
          return PluginResult.new(changed: false, failed: true, msg: "Can not remove patches.")
        end
        zypper_probe || zypper_post_probe_result(names, state, post_probe_msg)
      end

      private def zypper_present_result(packages : Array(String), urls : Array(String), names : Array(String),
                                        state : String, post_probe_msg : String?) : PluginResult
        return zypper_success(names, state) if packages.empty? && urls.empty?
        zypper_probe || zypper_post_probe_result(names, state, post_probe_msg)
      end

      private def split_names(names : Array(String), remove : Bool) : {Array(String), Array(String)}
        packages = [] of String
        urls = [] of String
        names.each do |name|
          if name.includes?("://") || name.ends_with?(".rpm")
            urls << name
          else
            prefix, pname, _version = zypper_split_name_version(name)
            if prefix != "-" && prefix != "+"
              prefix = remove ? "-" : "+"
            end
            packages << prefix + pname
          end
        end
        {packages, urls}
      end

      # split_name_version's 12.5.0 split: the sign prefix, then the first
      # version comparator.
      private def zypper_split_name_version(name : String) : {String, String, String}
        return {"", name, ""} if name.empty?
        prefix = ""
        body = name
        first = body[0]
        if first == '-' || first == '~' || first == '+'
          prefix = first == '~' ? "-" : first.to_s
          body = body[1..]
        end
        if match = body.match(/(.*?)((?:<|>|<=|>=|=)[0-9.\-]*)?$/)
          pname = match[1]
          version = match[2]? || ""
          {prefix, pname, version}
        else
          {prefix, body, ""}
        end
      end

      private def zypper_requested_names : Array(String)
        if members = non_string_member_list("name")
          return members.compact_map { |member| Krikri.python_str_scalar(member) unless member.raw.nil? }.reject(&.empty?)
        end
        if native = non_string_param("name")
          case native.raw
          when Array
            return native.as_a.map { |member| member.raw.nil? ? "" : list_member_text(member) }.reject(&.empty?)
          when Int64, Float64, Bool
            return [Krikri.python_str_scalar(native)]
          end
        end
        raw = @params["name"]? || ""
        raw.split(',').reject(&.empty?)
      end

      private def list_member_text(member : JSON::Any) : String
        case member.raw
        when String               then member.as_s
        when Bool, Int64, Float64 then Krikri.python_str_scalar(member)
        when Hash, Array          then python_repr(member)
        else                           member.to_s
        end
      end

      private def zypper_probe : PluginResult?
        return nil if find_required_binary("zypper")
        PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::GetBinPath.missing_executable_error("zypper", @bin_searched_paths))
      end

      private def zypper_success(names : Array(String), state : String) : PluginResult
        result = PluginResult.new(changed: false, failed: false, key_order: SUCCESS_KEY_ORDER)
        result.extra["rc"] = JSON::Any.new(0_i64)
        result.extra["name"] = JSON::Any.new(names.map { |entry| JSON::Any.new(entry) })
        result.extra["state"] = JSON::Any.new(state)
        result.extra["update_cache"] = JSON::Any.new(zypper_update_cache?)
        result
      end

      private def zypper_post_probe_result(names : Array(String), state : String, post_probe_msg : String?) : PluginResult
        if msg = post_probe_msg
          PluginResult.new(changed: false, failed: true, msg: msg)
        else
          zypper_success(names, state)
        end
      end
    end
  end
end
