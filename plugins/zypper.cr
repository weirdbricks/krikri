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
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/get_bin_path"

module Krikri
  class ZypperPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # community.general.zypper's argument_spec, name => aliases, in
    # declaration order.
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

    protected def bool_params : Array(String)
      %w[disable_gpg_check auto_import_keys disable_recommends force
        force_resolution update_cache oldpackage allow_vendor_change
        replacefiles clean_deps simple_errors quiet skip_post_errors]
    end

    # Real resolves the alias to the canonical key before argspec
    # validation, so a bad `refresh:` value is reported as update_cache.
    protected def bool_param_aliases : Hash(String, String)
      {"refresh" => "update_cache"}
    end

    def execute : PluginResult
      if error = validate_arguments
        return attach_alias_warnings(error)
      end

      names = requested_names
      state = coerced_state
      check_mode = true?(@params["_ansible_check_mode"]?)

      # main(): the repository refresh runs first, and only outside check
      # mode, so its probe can be the first failure for a bad invocation
      # that would otherwise be refused later (a specific-package
      # dist-upgrade, for instance).
      if update_cache? && !check_mode
        if error = probe_zypper
          return attach_alias_warnings(error)
        end
      end

      result = dispatch(names, state)
      attach_alias_warnings(result)
    end

    private def dispatch(names : Array(String), state : String) : PluginResult
      return update_all(names, state) if update_all?(names, state)
      return dist_upgrade_refusal if state == "dist-upgrade"

      packages, urls = split_names(names, remove: absent?(state))
      return absent_result(packages, urls, names, state) if absent?(state)

      present_result(packages, urls, names, state)
    end

    private def absent?(state : String) : Bool
      state == "absent" || state == "removed"
    end

    private def update_cache? : Bool
      true?(@params["update_cache"]? || @params["refresh"]?)
    end

    private def update_all?(names : Array(String), state : String) : Bool
      names == ["*"] && (state == "latest" || state == "dist-upgrade")
    end

    # package_update_all: its get_cmd probe is the first zypper contact.
    private def update_all(names : Array(String), state : String) : PluginResult
      probe_zypper || post_probe_success(names, state)
    end

    private def dist_upgrade_refusal : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "Can not dist-upgrade specific packages.")
    end

    # package_absent's own refusals all precede get_installed_state, whose
    # command builder is the one that probes for zypper (even for an empty
    # package list, which it queries before the "nothing to remove" return).
    private def absent_result(packages : Array(String), urls : Array(String), names : Array(String), state : String) : PluginResult
      if packages.any?(&.starts_with?('+'))
        return PluginResult.new(changed: false, failed: true,
          msg: "Can not combine '+' prefix with state=remove/absent.")
      end
      return PluginResult.new(changed: false, failed: true, msg: "Can not remove via URL.") unless urls.empty?
      if @params["type"]? == "patch"
        return PluginResult.new(changed: false, failed: true, msg: "Can not remove patches.")
      end
      probe_zypper || post_probe_success(names, state)
    end

    # package_present: for state=present an already-installed package is
    # filtered out by a search probe BEFORE any early return, so a
    # versionless spec probes even though krikri cannot run the search;
    # a versioned spec skips that search but still probes at install.
    # Either way a non-empty present/latest task probes - only the empty
    # list returns without touching zypper (issue #2541).
    private def present_result(packages : Array(String), urls : Array(String), names : Array(String), state : String) : PluginResult
      return success(names, state) if packages.empty? && urls.empty?
      probe_zypper || post_probe_success(names, state)
    end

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

    # AnsibleModule construction, in arg_spec.py's own order: aliases are
    # resolved first (an alias spelling overwrites the canonical key and
    # warns when both are given), then required, then types in spec
    # declaration order (name list-of-str, bools, then the values pass for
    # state/type choices), with unsupported params appended LAST - all of
    # it before main() ever reaches the zypper binary, and a module
    # surfaces its FIRST error, so a task carrying both a typo and a
    # missing `name:` fails "missing required arguments: name"
    # (live-verified vs 2.21.6, issue #2170; alias/type/null widening
    # issue #2541).
    private def validate_arguments : PluginResult?
      resolve_param_aliases!(SPEC)

      unless @params.has_key?("name")
        return PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: name")
      end

      if error = name_type_error
        return error
      end

      begin
        validate_bool_params!
      rescue error : BoolParamError
        return PluginResult.new(changed: false, failed: true, msg: error.message || "")
      end

      if error = choice_error("state", STATE_CHOICES)
        return error
      end
      if error = choice_error("type", TYPE_CHOICES)
        return error
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_module_name, unsupported, SPEC)
      end

      nil
    end

    # _handle_aliases warns once per option spelled both ways and the
    # warning rides every result (live-verified vs 2.21.6, issue #2541;
    # same rule rpm_package implements for yum/dnf). Attached here rather
    # than relying on the controller's spec-table pass because this
    # plugin resolves aliases itself, before any failure can return.
    private def attach_alias_warnings(result : PluginResult) : PluginResult
      warnings = [] of String
      warnings << "Both option name and its alias pkg are set." if @params.has_key?("name") && @params.has_key?("pkg")
      if @params.has_key?("update_cache") && @params.has_key?("refresh")
        warnings << "Both option update_cache and its alias refresh are set."
      end
      return result if warnings.empty?
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      texts = existing.map { |entry| entry.as_s? || entry.to_s }
      warnings.each { |warning| texts << warning unless texts.includes?(warning) }
      result.extra["warnings"] = JSON::Any.new(texts.map { |text| JSON::Any.new(text) })
      result
    end

    # check_type_list + elements='str': a comma string splits, a number
    # becomes its one string, a dict/None cannot convert, and a list
    # member is str-coerced (None members become "" via check_type_str).
    # The demoted @params text has already lost the container/null
    # distinction, so the native value is consulted where the wire kept
    # it and the null bookkeeping where it did not.
    private def name_type_error : PluginResult?
      if explicit_null_param?("name")
        return PluginResult.new(changed: false, failed: true,
          msg: "argument 'name' is of type NoneType and we were unable to convert to list: " \
               "<class 'NoneType'> cannot be converted to a list")
      end
      native = non_string_param("name") || non_string_member_list("name")
      return nil unless native
      raw = native.is_a?(Array(JSON::Any)) ? native.first? : native
      return nil unless raw
      value = raw.is_a?(Array(JSON::Any)) ? nil : raw
      return nil unless value
      case value.raw
      when Hash
        PluginResult.new(changed: false, failed: true,
          msg: "argument 'name' is of type dict and we were unable to convert to list: " \
               "<class 'dict'> cannot be converted to a list")
      end
    end

    # The values pass: state/type carry no type= in the spec, so
    # check_type_str (default) converts first - None becomes "" (which
    # then fails choices as an empty got:), a container reprs Python-style,
    # and a native bool/int/float stringifies before the comparison.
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

    # state after argspec: the explicit-null "" and every non-choice
    # spelling already failed validation, so an absent state is the
    # spec default and a present one is the validated choice.
    private def coerced_state : String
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

    # get_want_state: anything URL-shaped is fetched rather than named,
    # everything else is a package spec. split_name_version keeps a
    # leading +/- (mapping ~/ to -, a removal), strips it before the
    # version split, and get_want_state re-adds the state's sign only
    # when no sign was given - so a `~foo` present spec is a removal and
    # a `-foo` absent spec stays one, while `+foo` absent is refused by
    # package_absent before any probe. No whitespace stripping: a
    # leading space is part of the package name real queries.
    private def split_names(names : Array(String), remove : Bool) : {Array(String), Array(String)}
      packages = [] of String
      urls = [] of String
      names.each do |name|
        if name.includes?("://") || name.ends_with?(".rpm")
          urls << name
        else
          prefix, pname, _version = split_name_version(name)
          if prefix != '-' && prefix != '+'
            prefix = remove ? "-" : "+"
          end
          packages << prefix + pname
        end
      end
      {packages, urls}
    end

    # split_name_version's own split (12.5.0): the sign prefix, then the
    # first version comparator. The version text is returned for the
    # callers that need shouldinstall's distinction, but the probe-only
    # branches only need the signed name package_absent/package_present
    # would build.
    private def split_name_version(name : String) : {String, String, String}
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

    # main()'s filtered list: the argspec-coerced name (comma string
    # split, list members str-coerced) minus empty spellings. List
    # members arrive comma-joined on the demoted wire, so re-splitting
    # the joined text reproduces check_type_list's split - except a
    # member that itself carried a comma, which real keeps whole; the
    # native member list is consulted for that case.
    private def requested_names : Array(String)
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

    private def probe_zypper : PluginResult?
      return nil if find_required_binary("zypper")
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::GetBinPath.missing_executable_error("zypper", @bin_searched_paths))
    end

    # The result main()'s exit_json emits when nothing changed: the
    # probe-only port answers for the branches that return before any
    # zypper run (empty name, absent with nothing installed to query is
    # still probed, so only present/latest no-ops land here), and real
    # deletes stdout/stderr from that unchanged result, leaving
    # rc/name/state/update_cache beside changed. `name` is the filtered
    # list main() echoes (empty spellings removed, alias-resolved),
    # never the raw task value.
    private def success(names : Array(String), state : String) : PluginResult
      result = PluginResult.new(changed: false, failed: false,
        key_order: %w[changed rc name state update_cache])
      result.extra["rc"] = JSON::Any.new(0_i64)
      result.extra["name"] = JSON::Any.new(names.map { |entry| JSON::Any.new(entry) })
      result.extra["state"] = JSON::Any.new(state)
      result.extra["update_cache"] = JSON::Any.new(update_cache?)
      result
    end

    # Post-probe surface unported (see header): a task whose probe
    # succeeds but whose real work is not modelled still answers
    # unchanged, but with the same exit_json keys real would carry - so a
    # debug/register consumer sees rc/name/state/update_cache instead of
    # an empty result (issue #2541).
    private def post_probe_success(names : Array(String), state : String) : PluginResult
      success(names, state)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::ZypperPlugin.new(config)
plugin.run
