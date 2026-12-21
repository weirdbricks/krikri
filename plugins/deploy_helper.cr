#!/usr/bin/env crystal

require "json"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/plugin_helpers/rmtree_errors"

module Krikri
  # community.general.deploy_helper - the release-directory/symlink/fact
  # helper module mbaran0v.ansible_role_prometheus_nginxlog_exporter calls as
  # the bare `deploy_helper:` (issue #2003, rocky round round29931786). The
  # task was dropped as an unimplemented plugin (`skipping:`), so the
  # `deploy_helper` fact the role's install.yml is written around never
  # existed: the very next `file: dest: "{{ deploy_helper.new_release_path }}"`
  # task failed with "'deploy_helper' is undefined" (`fatal`), the block it
  # gates never ran and the run exited 4 where real answered `changed` and
  # exited 0 with 13 changed tasks.
  #
  # ansible-core 2.21 no longer ships the module - ansible_builtin_runtime.yml
  # redirects the bare and ansible.builtin./ansible.legacy. spellings to
  # community.general.deploy_helper - so this ports community.general 13.2.0's
  # module, including the parts the role does not exercise (finalize/clean
  # release pruning, state=absent, check mode) since roles use them in the
  # same install pattern.
  #
  # Quirks kept, because real's own documented behaviour depends on them:
  #   - `release` is optional for state=present but REQUIRED for
  #     state=finalize (required_if); with no release, present/query
  #     generate a `%Y%m%d%H%M%S` local timestamp, which is why the module
  #     is not idempotent unless a release is passed.
  #   - the returned `deploy_helper` fact is only produced by
  #     query/present/absent (absent returns an empty LIST, destroying any
  #     earlier fact).
  #   - `releases_path` is a plain str option, so (unlike path/shared_path/
  #     current_path, which are path-typed) it is NOT `~`/`$VAR` expanded
  #     before being joined onto `path`.
  #   - `create_path` counts a missing directory as changed even in check
  #     mode, while `remove_unfinished_link` short-circuits on check mode
  #     and reports no change at all.
  #   - old releases are pruned by directory ctime (os.path.getctime is
  #     st_ctime on Linux), newest first, and keep_releases does not count
  #     the reserved new release.
  class DeployHelperPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation
    include PluginHelpers::FileAttrs

    STATES = ["present", "absent", "clean", "finalize", "query"]

    # The module's argument_spec plus add_file_common_args=True's
    # FILE_COMMON_ARGUMENTS entries - together these are what real's
    # "Supported parameters include:" list is built from.
    ARG_SPEC = {
      "path"                => ["dest"],
      "release"             => [] of String,
      "releases_path"       => [] of String,
      "shared_path"         => [] of String,
      "current_path"        => [] of String,
      "keep_releases"       => [] of String,
      "clean"               => [] of String,
      "unfinished_filename" => [] of String,
      "state"               => [] of String,
      "mode"                => [] of String,
      "owner"               => [] of String,
      "group"               => [] of String,
      "seuser"              => [] of String,
      "serole"              => [] of String,
      "selevel"             => [] of String,
      "setype"              => [] of String,
      "attributes"          => ["attr"],
      "unsafe_writes"       => [] of String,
    }

    # The module's own `type: bool` option plus the one add_file_common_args
    # merges in, in the merged spec's declaration order. Real's type pass
    # covers both before anything in the module body runs, and only the
    # first error is surfaced - which is why an unconvertible
    # `unsafe_writes: tfgboe` fails a task whose own options are all fine
    # (issue #2522).
    protected def bool_params : Array(String)
      ["clean", "unsafe_writes"]
    end

    # Everything gather_facts works out before the state's own work starts,
    # plus the fact real returns for the states that return one.
    private record Context,
      state : String,
      path : String,
      releases_path : String,
      current_path : String,
      shared_path : String?,
      release : String?,
      new_release_path : String?,
      unfinished_filename : String,
      keep_releases : Int32,
      clean : Bool,
      check_mode : Bool,
      facts : Hash(String, JSON::Any)

    @alias_warnings = [] of String

    def execute : PluginResult
      # AnsibleModule._handle_aliases runs before every argument check:
      # the alias spelling overwrites the canonical option's value and
      # warns when both were spelled.
      if @params.has_key?("path") && @params.has_key?("dest")
        @alias_warnings << "Both option path and its alias dest are set."
      end
      if @params.has_key?("attributes") && @params.has_key?("attr")
        @alias_warnings << "Both option attributes and its alias attr are set."
      end
      resolve_param_aliases!({"path" => ["dest"], "attributes" => ["attr"]})

      result = if failure = argument_failure
                 failure
               else
                 context = build_context
                 case context.state
                 when "present"  then present_state(context)
                 when "finalize" then finalize_state(context)
                 when "clean"    then clean_state(context)
                 when "absent"   then absent_state(context)
                 else                 finish(context.state, 0, context.facts, true)
                 end
               end
      attach_alias_warnings(result)
    end

    # AnsibleModule.warn's alias-conflict list rides every fail_json/
    # exit_json result, but a module crash rebuilds its result without it.
    private def attach_alias_warnings(result : PluginResult) : PluginResult
      return result if @alias_warnings.empty?
      return result if ModuleCrashWording.crash_msg?(result.msg)
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(
        @alias_warnings.map { |text| JSON::Any.new(text) } + existing.to_a)
      result
    end

    private def build_context : Context
      state = @params["state"]?.presence || "present"
      # argument_failure already refused a task without path/dest.
      path = expand_path_param(@params["path"]? || "")
      # str-typed options keep an explicit null/empty string as "" (the
      # default only applies when the key is absent); path-typed ones
      # expand to "" and os.path.join then produces the trailing slash.
      releases_path = py_join(path, raw_str_option("releases_path", "releases"))
      current_path = py_join(path, expand_path_param(raw_str_option("current_path", "current")))
      shared = shared_path_for(path)
      unfinished_filename = raw_str_option("unfinished_filename", "DEPLOY_UNFINISHED")
      release = release_param_value

      previous_release, previous_release_path = last_release(current_path)
      if release.nil? && (state == "query" || state == "present")
        release = Time.local.to_s("%Y%m%d%H%M%S")
      end
      new_release_path = release ? py_join(releases_path, release) : nil

      Context.new(
        state: state,
        path: path,
        releases_path: releases_path,
        current_path: current_path,
        shared_path: shared,
        release: release,
        new_release_path: new_release_path,
        unfinished_filename: unfinished_filename,
        keep_releases: keep_releases_param,
        clean: bool_param_value("clean", true),
        check_mode: true?(@params["_ansible_check_mode"]?),
        facts: facts_hash(path, current_path, releases_path, shared,
          previous_release, previous_release_path, release, new_release_path,
          unfinished_filename)
      )
    end

    # A present key's value (explicit null already demoted to "") or the
    # option's default when the key is absent.
    private def raw_str_option(key : String, default : String) : String
      @params.has_key?(key) ? (@params[key]? || "") : default
    end

    # Python truthiness: None and "" are both falsey (so finalize crashes
    # in os.path.join(None, ...) for either, while present/query generate
    # a timestamp).
    private def release_param_value : String?
      return nil unless @params.has_key?("release")
      return nil if explicit_null_param?("release")
      raw = @params["release"]? || ""
      raw.empty? ? nil : raw
    end

    # real's argument validation, in the order ArgumentSpecValidator appends
    # its errors: required, then type conversion, then choices, then
    # required_if, then unsupported parameters last.
    private def argument_failure : PluginResult?
      # Real's required check is key PRESENCE, not truthiness: a `path:`
      # that rendered to null still counts as supplied, and the path-typed
      # coercion then turns it into '' (check_type_str's None -> ''
      # equivalency, kept for pre-2.19 behaviour), so the module reaches
      # os.makedirs('') and crashes there. manala.deploy's defaults leave
      # `manala_deploy_dir: ~`, which diverged here as a spurious
      # "missing required arguments: path" (issue #2286, round
      # round29938549).
      return missing_required_error(["path"]) unless @params.has_key?("path")

      if failure = keep_releases_failure
        return failure
      end

      begin
        validate_bool_params!
      rescue ex : BoolParamError
        return PluginResult.new(changed: false, failed: true, msg: ex.message || "invalid boolean parameter")
      end

      state = @params["state"]?.presence || "present"
      if @params.has_key?("state")
        given = @params["state"]? || ""
        return choices_error("state", STATES, given) unless STATES.includes?(given)
      end

      # required_if's count_terms tests key PRESENCE: an explicit null or
      # empty release satisfies it, then crashes in the module body.
      if state == "finalize" && !@params.has_key?("release")
        return PluginResult.new(changed: false, failed: true,
          msg: "state is finalize but all of the following are missing: release")
      end

      unsupported = unsupported_param_keys(@params, ARG_SPEC)
      return unsupported_params_error(invoked_module_name, unsupported, ARG_SPEC) unless unsupported.empty?

      nil
    end

    # Real's AnsibleModule self._name is the task's own action string, so
    # the unsupported-parameters message quotes the SOURCE spelling: an
    # FQCN task prints the FQCN while a `collections:`-scoped bare
    # `deploy_helper:` prints the bare name (live-verified vs 2.21.6,
    # issue #2159). The executor hands that spelling in
    # `_ansible_action_name`; `_module_name` is the resolved FQCN the task
    # was dispatched as, which only matches it for an FQCN task.
    private def invoked_module_name : String
      @params["_ansible_action_name"]? || @params["_module_name"]? ||
        "community.general.deploy_helper"
    end

    private def present_state(context : Context) : PluginResult
      if failure = check_link(context.current_path)
        return failure
      end

      changes = 0
      changed, failure = create_path(context.path, context.check_mode)
      return failure if failure
      changes += 1 if changed

      changed, failure = create_path(context.releases_path, context.check_mode)
      return failure if failure
      changes += 1 if changed

      if shared = context.shared_path
        changed, failure = create_path(shared, context.check_mode)
        return failure if failure
        changes += 1 if changed
      end

      finish(context.state, changes, context.facts, true)
    end

    private def finalize_state(context : Context) : PluginResult
      if context.keep_releases <= 0
        return PluginResult.new(changed: false, failed: true, msg: "'keep_releases' should be at least 1")
      end
      # required_if only checks key presence, so release: null/"" reaches
      # the module body with new_release_path None, and os.path.join raises
      # this uncaught TypeError.
      release_path = context.new_release_path
      if release_path.nil?
        return PluginResult.module_crash("expected str, bytes or os.PathLike object, not NoneType", include_detail: false)
      end

      changes = 0
      changed, failure = remove_unfinished_file(release_path, context.unfinished_filename, context.check_mode)
      return failure if failure
      changes += 1 if changed

      changed, failure = create_link(release_path, context.current_path,
        context.unfinished_filename, context.check_mode)
      return failure if failure
      changes += 1 if changed

      if context.clean
        changed, failure = prune_releases(context)
        return failure if failure
        changes += 1 if changed
      end

      finish(context.state, changes, nil, false)
    end

    private def clean_state(context : Context) : PluginResult
      changes = 0
      changed, failure = prune_releases(context)
      return failure if failure
      changes += 1 if changed
      finish(context.state, changes, nil, false)
    end

    private def absent_state(context : Context) : PluginResult
      changed, failure = delete_path(context.path, context.check_mode)
      return failure if failure
      # real replaces any earlier fact with an EMPTY LIST here.
      finish(context.state, changed ? 1 : 0, nil, true)
    end

    # finalize+clean and state=clean share these three steps, in real's
    # order.
    private def prune_releases(context : Context) : {Bool, PluginResult?}
      changed_any = false

      changed, failure = remove_unfinished_link(context.path, context.release,
        context.unfinished_filename, context.check_mode)
      return {false, failure} if failure
      changed_any ||= changed

      changed, failure = remove_unfinished_builds(context.releases_path,
        context.unfinished_filename, context.check_mode)
      return {false, failure} if failure
      changed_any ||= changed

      changed, failure = cleanup(context.releases_path, context.release,
        context.keep_releases, context.check_mode)
      return {false, failure} if failure
      {changed_any || changed, nil}
    end

    # check_type_int over keep_releases' default-5 option:
    #   * explicit None fails (the default is not None, so the type pass
    #     runs on it);
    #   * a native bool is an int subclass and passes untouched;
    #   * an integral native float passes, a fractional one reports the
    #     float's own type/repr;
    #   * a container reports its own type/repr;
    #   * a string goes through Decimal ("1.0"/"1_000" convert).
    private def keep_releases_failure : PluginResult?
      return nil unless @params.has_key?("keep_releases")
      if explicit_null_param?("keep_releases")
        return int_none_failure
      end

      if native = non_string_param("keep_releases")
        return keep_releases_native_failure(native)
      end
      keep_releases_string_failure(@params["keep_releases"]? || "")
    end

    private def keep_releases_native_failure(native : JSON::Any) : PluginResult?
      case raw = native.raw
      when Nil
        int_none_failure
      when Bool, Int64, Int32
        nil
      when Float64
        raw.finite? && raw == raw.trunc ? nil : int_type_failure("float", python_float_repr(raw))
      when Array
        int_type_failure("list", python_repr(native))
      when Hash
        int_type_failure("dict", python_repr(native))
      when String
        keep_releases_string_failure(raw)
      end
    end

    private def keep_releases_string_failure(raw : String) : PluginResult?
      return nil if int_convertible?(raw)
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'keep_releases' is of type str and we were unable to convert to int: " \
             "\"#{python_repr_string(raw)}\" cannot be converted to an int")
    end

    private def int_none_failure : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'keep_releases' is of type NoneType and we were unable to convert to int: " \
             "\"None\" cannot be converted to an int")
    end

    private def int_type_failure(type_name : String, repr : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "argument 'keep_releases' is of type #{type_name} and we were unable to convert to int: " \
             "\"#{repr}\" cannot be converted to an int")
    end

    private def keep_releases_param : Int32
      return 5 unless @params.has_key?("keep_releases")
      if native = non_string_param("keep_releases")
        case raw = native.raw
        when Bool
          return raw ? 1 : 0
        when Int64, Int32
          return clamp_int32(raw.to_i64.to_big_i)
        when Float64
          return clamp_int32(BigDecimal.new(raw.to_s).to_big_i) if raw.finite? && raw == raw.trunc
        when String
          return clamp_int32(BigDecimal.new(raw.strip).to_big_i)
        end
      end
      clamp_int32(BigDecimal.new((@params["keep_releases"]? || "5").strip).to_big_i)
    rescue
      5
    end

    # Ansible compares/slices with unbounded Python ints; clamping to the
    # Int32 range keeps the sign and the relation to any directory count.
    private def clamp_int32(value : BigInt) : Int32
      return Int32::MAX if value > Int32::MAX.to_big_i
      return Int32::MIN if value < Int32::MIN.to_big_i
      value.to_i32
    end

    # check_type_bool's converted value (validation already guaranteed the
    # literal is legal): a native bool/int/float/string, or a plain wire
    # string, with the option's default when the key is absent.
    private def bool_param_value(key : String, default : Bool) : Bool
      return default unless @params.has_key?(key)
      return false if explicit_null_param?(key)
      if native = non_string_param(key)
        case raw = native.raw
        when Bool
          return raw
        when Int64, Int32
          return raw != 0
        when Float64
          return raw != 0.0
        when String
          return PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(raw.downcase.strip)
        end
      end
      text = (@params[key]? || "").downcase.strip
      PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(text)
    end

    # shared_path is a path-typed option whose default is "shared"; an
    # explicit empty string means "no shared folder at all" (None in real).
    private def shared_path_for(path : String) : String?
      raw = @params["shared_path"]?
      return py_join(path, "shared") if raw.nil?
      expanded = expand_path_param(raw)
      expanded.empty? ? nil : py_join(path, expanded)
    end

    # path-type params go through os.path.expanduser+expandvars before real
    # joins them onto `path`.
    private def expand_path_param(raw : String) : String
      expand_tilde(expand_dollar_vars(raw))
    end

    # os.path.join: an absolute second component replaces the first, and an
    # empty first component yields the second unchanged.
    private def py_join(dir : String, sub : String) : String
      return sub if sub.starts_with?('/')
      return sub if dir.empty?
      dir.ends_with?('/') ? "#{dir}#{sub}" : "#{dir}/#{sub}"
    end

    private def facts_hash(path : String, current_path : String, releases_path : String,
                           shared_path : String?, previous_release : String?,
                           previous_release_path : String?, release : String?,
                           new_release_path : String?, unfinished_filename : String) : Hash(String, JSON::Any)
      {
        "project_path"          => JSON::Any.new(path),
        "current_path"          => JSON::Any.new(current_path),
        "releases_path"         => JSON::Any.new(releases_path),
        "shared_path"           => json_value(shared_path),
        "previous_release"      => json_value(previous_release),
        "previous_release_path" => json_value(previous_release_path),
        "new_release"           => json_value(release),
        "new_release_path"      => json_value(new_release_path),
        "unfinished_filename"   => JSON::Any.new(unfinished_filename),
      }
    end

    private def json_value(value : String?) : JSON::Any
      value ? JSON::Any.new(value) : JSON::Any.new(nil)
    end

    # real's module result: `state` first, the fact for the states that
    # return one, and `changed` last.
    private def finish(state : String, changes : Int32, facts : Hash(String, JSON::Any)?,
                       include_facts : Bool) : PluginResult
      result = PluginResult.new(changed: changes > 0, failed: false)
      result.extra["state"] = JSON::Any.new(state)
      if include_facts
        fact = facts ? JSON::Any.new(facts) : JSON::Any.new([] of JSON::Any)
        result.extra["ansible_facts"] = JSON::Any.new({"deploy_helper" => fact})
      end
      result
    end

    # os.path.lexists: a dangling symlink counts as present.
    private def lexists?(path : String) : Bool
      File.symlink?(path) || File.exists?(path)
    end

    # os.path.realpath(strict=False): resolves a symlink even when its
    # target does not exist (Crystal's File.real_path raises ENOENT on a
    # dangling link, which made a dangling `current` report its own name as
    # previous_release instead of the missing target's).
    private def real_path(path : String) : String
      return Dir.current if path.empty?
      resolve_realpath(path, 0)
    end

    private def resolve_realpath(path : String, depth : Int32) : String
      return path if depth > 40
      absolute = path.starts_with?('/') ? path : File.join(Dir.current, path)
      raw_parts = absolute.split('/').reject(&.empty?)
      resolved = [] of String
      index = 0
      while index < raw_parts.size
        part = raw_parts[index]
        index += 1
        next if part == "."
        if part == ".."
          resolved.pop? unless resolved.empty?
          next
        end
        candidate = "/" + (resolved + [part]).join("/")
        if File.symlink?(candidate)
          target = File.readlink(candidate)
          target_parts = target.split('/').reject(&.empty?)
          remaining = target_parts + raw_parts[index..]
          if target.starts_with?('/')
            return resolve_realpath("/" + remaining.join("/"), depth + 1)
          else
            return resolve_realpath("/" + (resolved + remaining).join("/"), depth + 1)
          end
        end
        resolved << part
      end
      "/" + resolved.join("/")
    end

    private def last_release(current_path : String) : {String?, String?}
      return {nil, nil} unless lexists?(current_path)
      real = real_path(current_path)
      {File.basename(real), real}
    end

    private def not_a_directory(path : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "#{path} exists but is not a directory")
    end

    private def check_link(path : String) : PluginResult?
      return nil unless lexists?(path)
      return nil if File.symlink?(path)
      PluginResult.new(changed: false, failed: true, msg: "#{path} exists but is not a symbolic link")
    end

    private def create_path(path : String, check_mode : Bool) : {Bool, PluginResult?}
      created = false
      if lexists?(path)
        return {false, not_a_directory(path)} unless File.directory?(path)
      else
        created = true
        unless check_mode
          begin
            Dir.mkdir_p(path)
          rescue ex : File::Error
            return {false, mkdir_failure(path, ex)}
          end
        end
      end

      # set_directory_attributes_if_different runs on a just-created path too.
      attrs_changed, failure = apply_directory_attrs(path, check_mode)
      return {created, failure} if failure
      {created || attrs_changed, nil}
    end

    # basic.py set_directory_attributes_if_different's order: secontext,
    # owner, group, mode, attributes; each setter expands ~/$VARS on the
    # path it stats. In check mode the setters still detect differences
    # (and fail a bad owner lookup), but a missing path short-circuits them.
    private def apply_directory_attrs(path : String, check_mode : Bool) : {Bool, PluginResult?}
      attrs_path = expand_path_param(path)
      return {false, nil} unless File.exists?(attrs_path)

      changed = false
      se_changed, failure = apply_secontext(attrs_path, check_mode)
      return {false, failure} if failure
      changed = changed || se_changed

      base_changed, failure = apply_file_attrs(attrs_path, check_mode, report_in_check_mode: true)
      return {false, failure} if failure
      changed = changed || base_changed

      attr_changed, failure = apply_attributes(attrs_path, check_mode)
      return {false, failure} if failure
      changed = changed || attr_changed
      {changed, nil}
    end

    private def apply_secontext(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless pending = pending_secontext_change(path)
      current, desired = pending
      return {true, nil} if check_mode
      if err = set_selinux_context(path, desired)
        return {false, selinux_context_failure(path, err, current, desired, secontext_input_was)}
      end
      {true, nil}
    end

    # attributes:/attr: (chattr flags) - fails with fail_json(path=...,
    # msg='chattr failed', details='Error while setting attributes: ...')
    # when chattr exits nonzero or writes stderr; a host without chattr
    # leaves changed untouched, as basic.py's get_bin_path('chattr') does.
    private def apply_attributes(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless @params.has_key?("attributes")
      return {false, nil} if explicit_null_param?("attributes")
      attributes = @params["attributes"]?
      return {false, nil} if attributes.nil?

      existing = current_attr_flags(path)
      mod, flags = attribute_tokens(attributes)
      return {false, nil} unless attributes_differ?(existing, flags, mod)

      chattr = chattr_binary || return {false, nil}
      return {true, nil} if check_mode

      result = remote_exec("#{shell_single_quote(chattr)} #{shell_single_quote(mod.to_s + flags)} #{shell_single_quote(path)}")
      if result[:exit_code] != 0 || !result[:stderr].empty?
        failure = PluginResult.new(changed: false, failed: true, msg: "chattr failed", path: path)
        failure.extra["details"] = JSON::Any.new(
          "Error while setting attributes: #{result[:stdout]}#{result[:stderr]}")
        add_path_info(failure, path)
        return {false, failure}
      end
      {true, nil}
    end

    private def attribute_tokens(attributes : String) : {Char, String}
      if attributes.starts_with?('-') || attributes.starts_with?('+')
        {attributes[0], attributes[1..]}
      else
        {'=', attributes}
      end
    end

    private def attributes_differ?(existing : String, flags : String, mod : Char) : Bool
      !flags.empty? && (existing != flags || mod == '-')
    end

    # get_file_attributes(include_version=False): `lsattr -d <path>`'s first
    # whitespace field with the dash padding stripped; an lsattr failure is
    # empty flags, never an error.
    private def current_attr_flags(path : String) : String
      result = remote_exec("lsattr -d #{shell_single_quote(path)}")
      return "" unless result[:exit_code] == 0
      fields = result[:stdout].strip.split
      return "" if fields.empty?
      fields[0].delete('-').strip
    end

    # os.makedirs' OSError is uncaught inside real's module, so ansible-core
    # reports it as the module-crash chain "Task failed: Module failed: <os
    # error>" rather than a fail_json msg - the shape a blank `path:` gets
    # once it has been coerced to '' (issue #2286).
    private def mkdir_failure(path : String, error : File::Error) : PluginResult
      errno = error.os_error.try(&.value)
      if (errno == 17 || errno == 20) && non_directory_parent?(path)
        return PluginResult.module_crash("[Errno 20] Not a directory: '#{path}'", include_detail: false)
      end
      PluginResult.module_crash(python_os_error_text(path, error), include_detail: false)
    end

    # os.makedirs reports an existing non-directory parent as ENOTDIR on
    # the target path; Crystal's Dir.mkdir_p surfaces EEXIST instead.
    private def non_directory_parent?(path : String) : Bool
      probe = path.rstrip('/')
      return false if probe.empty?
      current = File.dirname(probe)
      loop do
        break if current.empty? || current == "/" || current == "."
        if File.exists?(current) || File.symlink?(current)
          return !File.directory?(current)
        end
        parent = File.dirname(current)
        break if parent == current
        current = parent
      end
      false
    end

    # Python's OSError.__str__ for a str path: "[Errno N] <reason>: '<path>'".
    private def python_os_error_text(path : String, error : Exception) : String
      if error.is_a?(File::Error) && (errno = error.os_error)
        "[Errno #{errno.value}] #{errno.message}: '#{path}'"
      else
        error.message || "OSError"
      end
    end

    # os.symlink/os.rename OSError.__str__ carries both paths.
    private def python_os_error_pair_text(from : String, to : String, error : Exception) : String
      if error.is_a?(File::Error) && (errno = error.os_error)
        "[Errno #{errno.value}] #{errno.message}: '#{from}' -> '#{to}'"
      else
        error.message || "OSError"
      end
    end

    private def python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Hash(String, JSON::Any)
        "{#{raw.map { |key, item| "#{python_repr_string(key)}: #{python_repr(item)}" }.join(", ")}}"
      when Array(JSON::Any)
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      when Nil
        "None"
      when Bool
        raw ? "True" : "False"
      when Int64, Int32
        raw.to_s
      when Float64
        python_float_repr(raw)
      else
        python_repr_string(raw.as(String))
      end
    end

    private def python_repr_string(raw : String) : String
      quote = raw.includes?('\'') && !raw.includes?('"') ? '"' : '\''
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          when quote then io << '\\' << char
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

    private def python_float_repr(value : Float64) : String
      return "nan" if value.nan?
      return (value > 0 ? "inf" : "-inf") if value.infinite?
      return "-0.0" if value.zero? && (1.0 / value) < 0
      if value == value.trunc && value.abs < 1e16
        "#{value.trunc.to_i64}.0"
      else
        text = value.to_s
        if e_pos = text.index('e')
          mantissa = text[0...e_pos].sub(/\.0\z/, "").sub(/\.\z/, "")
          exponent = text[(e_pos + 1)..]
          sign = exponent.starts_with?('-') ? "-" : "+"
          digits = exponent.lstrip("+-").rjust(2, '0')
          "#{mantissa}e#{sign}#{digits}"
        else
          text
        end
      end
    end

    private def delete_path(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless lexists?(path)
      return {false, not_a_directory(path)} unless File.directory?(path)
      unless check_mode
        # shutil.rmtree refuses a symbolic link with OSError("Cannot call
        # rmtree on a symbolic link", filename=path), whose str() is the
        # [Errno None] None: '<path>' text.
        if File.symlink?(path)
          return {false, PluginResult.new(changed: false, failed: true,
            msg: "rmtree failed: [Errno None] None: '#{path}'")}
        end
        begin
          FileUtils.rm_r(path)
        rescue ex : File::Error
          return {false, PluginResult.new(changed: false, failed: true,
            msg: "rmtree failed: #{RmtreeErrors.oserror_text(path, ex, RmtreeErrors.target_python_minor(@vars))}")}
        rescue ex
          return {false, PluginResult.new(changed: false, failed: true, msg: "rmtree failed: #{ex.message}")}
        end
      end
      {true, nil}
    end

    private def create_link(source : String, link_name : String, unfinished_filename : String,
                            check_mode : Bool) : {Bool, PluginResult?}
      unless File.symlink?(link_name)
        unless check_mode
          begin
            File.symlink(source, link_name)
          rescue ex : File::Error
            return {false, PluginResult.module_crash(
              python_os_error_pair_text(source, link_name, ex), include_detail: false)}
          end
        end
        return {true, nil}
      end

      return {false, nil} if real_path(link_name) == real_path(source)
      return {true, nil} if check_mode
      unless lexists?(source)
        return {false, PluginResult.new(changed: false, failed: true,
          msg: "the symlink target #{source} doesn't exists")}
      end

      tmp_link_name = "#{link_name}.#{unfinished_filename}"
      if File.symlink?(tmp_link_name)
        begin
          File.delete(tmp_link_name)
        rescue ex : File::Error
          return {false, PluginResult.module_crash(
            python_os_error_text(tmp_link_name, ex), include_detail: false)}
        end
      end
      begin
        File.symlink(source, tmp_link_name)
      rescue ex : File::Error
        return {false, PluginResult.module_crash(
          python_os_error_pair_text(source, tmp_link_name, ex), include_detail: false)}
      end
      begin
        File.rename(tmp_link_name, link_name)
      rescue ex : File::Error
        return {false, PluginResult.module_crash(
          python_os_error_pair_text(tmp_link_name, link_name, ex), include_detail: false)}
      end
      {true, nil}
    end

    private def remove_unfinished_file(new_release_path : String, unfinished_filename : String,
                                       check_mode : Bool) : {Bool, PluginResult?}
      unfinished_file_path = py_join(new_release_path, unfinished_filename)
      return {false, nil} unless lexists?(unfinished_file_path)
      return {true, nil} if check_mode
      begin
        File.delete(unfinished_file_path)
      rescue ex : File::Error
        return {false, PluginResult.module_crash(
          python_os_error_text(unfinished_file_path, ex), include_detail: false)}
      end
      {true, nil}
    end

    # os.listdir is unguarded in real, so a missing or non-directory
    # releases_path crashes with its OSError text even in check mode.
    private def list_dir(releases_path : String) : {Array(String), PluginResult?}
      begin
        {Dir.children(releases_path), nil}
      rescue ex : File::Error
        {[] of String, PluginResult.module_crash(
          python_os_error_text(releases_path, ex), include_detail: false)}
      end
    end

    private def remove_unfinished_builds(releases_path : String, unfinished_filename : String,
                                         check_mode : Bool) : {Bool, PluginResult?}
      entries, failure = list_dir(releases_path)
      return {false, failure} if failure
      changes = 0
      entries.each do |release|
        release_path = py_join(releases_path, release)
        next unless File.file?(py_join(release_path, unfinished_filename))
        if check_mode
          changes += 1
        else
          changed, failure = delete_path(release_path, check_mode)
          return {false, failure} if failure
          changes += 1 if changed
        end
      end
      {changes > 0, nil}
    end

    private def remove_unfinished_link(path : String, release : String?, unfinished_filename : String,
                                       check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} if release.nil?
      tmp_link_name = py_join(path, "#{release}.#{unfinished_filename}")
      # real checks `not check_mode and os.path.exists(...)`, so check mode
      # never reports this one.
      return {false, nil} if check_mode || !File.exists?(tmp_link_name)
      begin
        File.delete(tmp_link_name)
      rescue ex : File::Error
        return {false, PluginResult.module_crash(
          python_os_error_text(tmp_link_name, ex), include_detail: false)}
      end
      {true, nil}
    end

    private def cleanup(releases_path : String, reserve_version : String?, keep_releases : Int32,
                        check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless lexists?(releases_path)

      entries, failure = list_dir(releases_path)
      return {false, failure} if failure
      releases = entries.select { |name| File.directory?(py_join(releases_path, name)) }
      releases.delete(reserve_version) if reserve_version

      # Python's `releases[keep_releases:]`: a negative index counts from
      # the end (so -1 deletes only the oldest entry), and check mode's
      # `len(releases) > keep_releases` can even report a change for an
      # empty directory when keep_releases is negative.
      if check_mode
        return {releases.size > keep_releases, nil}
      end

      # getctime is st_ctime on Linux (a float in Python, so sub-second order
      # is real); ties keep os.listdir's own order, as Python's stable sort
      # does.
      ordered = releases.map_with_index { |name, index| {ctime_f(py_join(releases_path, name)), index, name} }
      ordered.sort! { |a, b| a[0] == b[0] ? a[1] <=> b[1] : b[0] <=> a[0] }

      start = keep_releases < 0 ? Math.max(releases.size.to_i64 + keep_releases.to_i64, 0_i64) : keep_releases.to_i64
      changes = 0
      ordered.each_with_index do |entry, index|
        next if index.to_i64 < start
        changed, failure = delete_path(py_join(releases_path, entry[2]), check_mode)
        return {false, failure} if failure
        changes += 1 if changed
      end
      {changes > 0, nil}
    end

    private def ctime_f(path : String) : Float64
      stat = raw_stat(path)
      return 0.0 unless stat
      {% if flag?(:darwin) %}
        stat.st_ctimespec.tv_sec.to_f + stat.st_ctimespec.tv_nsec / 1e9
      {% else %}
        stat.st_ctim.tv_sec.to_f + stat.st_ctim.tv_nsec / 1e9
      {% end %}
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DeployHelperPlugin.new(config)
plugin.run
