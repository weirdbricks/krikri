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

    def execute : PluginResult
      if failure = argument_failure
        return failure
      end

      context = build_context
      case context.state
      when "present"  then present_state(context)
      when "finalize" then finalize_state(context)
      when "clean"    then clean_state(context)
      when "absent"   then absent_state(context)
      else                 finish(context.state, 0, context.facts, true)
      end
    end

    private def build_context : Context
      state = @params["state"]?.presence || "present"
      # argument_failure already refused a task without path/dest.
      path = expand_path_param(@params["path"]?.presence || @params["dest"]?.presence || "")
      releases_path = py_join(path, @params["releases_path"]?.presence || "releases")
      current_path = py_join(path, expand_path_param(@params["current_path"]?.presence || "current"))
      shared = shared_path_for(path)
      unfinished_filename = @params["unfinished_filename"]?.presence || "DEPLOY_UNFINISHED"
      release = @params["release"]?.presence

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
        clean: true?(@params["clean"]?, true),
        check_mode: true?(@params["_ansible_check_mode"]?),
        facts: facts_hash(path, current_path, releases_path, shared,
          previous_release, previous_release_path, release, new_release_path,
          unfinished_filename)
      )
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
      return missing_required_error(["path"]) unless @params.has_key?("path") || @params.has_key?("dest")

      if value = invalid_int_param("keep_releases")
        return int_type_error("keep_releases", value)
      end
      validate_bool_params!

      state = @params["state"]?.presence || "present"
      if given = @params["state"]?
        return choices_error("state", STATES, given) unless STATES.includes?(given)
      end

      if state == "finalize" && @params["release"]?.presence.nil?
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
      # required_if guarantees a release with state=finalize.
      release_path = context.new_release_path
      return finish(context.state, 0, nil, false) unless release_path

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

    # The raw param text when it is not a plain integer (`int_convertible?`
    # is real's Decimal-based check, so "7.0"/"1_000" pass).
    private def invalid_int_param(name : String) : String?
      value = @params[name]?
      return nil if value.nil?
      int_convertible?(value) ? nil : value
    end

    private def keep_releases_param : Int32
      value = @params["keep_releases"]?
      return 5 if value.nil? || value.strip.empty?
      BigDecimal.new(value.strip).to_big_i.to_i32
    rescue
      # Unreachable: argument_failure already rejected a non-integer.
      5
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

    # os.path.realpath does not require the path to exist (it resolves the
    # components it can and leaves the rest alone), unlike Crystal's
    # File.real_path.
    private def real_path(path : String) : String
      lexists?(path) ? File.real_path(path) : File.expand_path(path)
    rescue
      File.expand_path(path)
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
      attrs_changed, failure = apply_file_attrs(path, check_mode)
      return {created, failure} if failure
      {created || attrs_changed, nil}
    end

    # os.makedirs' OSError is uncaught inside real's module, so ansible-core
    # reports it as the module-crash chain "Task failed: Module failed: <os
    # error>" rather than a fail_json msg - the shape a blank `path:` gets
    # once it has been coerced to '' (issue #2286).
    private def mkdir_failure(path : String, error : File::Error) : PluginResult
      detail = os_error_text(path, error)
      PluginResult.module_crash(detail, include_detail: false)
    end

    # Python's OSError.__str__ carries the errno's own wording and the path
    # repr, which is what the crash chain above shows.
    private def os_error_text(path : String, error : File::Error) : String
      errno = error.os_error.try(&.value)
      case errno
      when  1 then "[Errno 1] Operation not permitted: '#{path}'"
      when  2 then "[Errno 2] No such file or directory: '#{path}'"
      when 13 then "[Errno 13] Permission denied: '#{path}'"
      when 17 then "[Errno 17] File exists: '#{path}'"
      when 20 then "[Errno 20] Not a directory: '#{path}'"
      else         errno ? "[Errno #{errno}] #{error.message}" : (error.message || "")
      end
    end

    private def delete_path(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless lexists?(path)
      return {false, not_a_directory(path)} unless File.directory?(path)
      unless check_mode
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
        File.symlink(source, link_name) unless check_mode
        return {true, nil}
      end

      return {false, nil} if real_path(link_name) == real_path(source)
      return {true, nil} if check_mode
      unless lexists?(source)
        return {false, PluginResult.new(changed: false, failed: true,
          msg: "the symlink target #{source} doesn't exists")}
      end

      tmp_link_name = "#{link_name}.#{unfinished_filename}"
      File.delete(tmp_link_name) if File.symlink?(tmp_link_name)
      File.symlink(source, tmp_link_name)
      File.rename(tmp_link_name, link_name)
      {true, nil}
    end

    private def remove_unfinished_file(new_release_path : String, unfinished_filename : String,
                                       check_mode : Bool) : {Bool, PluginResult?}
      unfinished_file_path = py_join(new_release_path, unfinished_filename)
      return {false, nil} unless lexists?(unfinished_file_path)
      File.delete(unfinished_file_path) unless check_mode
      {true, nil}
    end

    private def remove_unfinished_builds(releases_path : String, unfinished_filename : String,
                                         check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless Dir.exists?(releases_path)
      changes = 0
      Dir.children(releases_path).each do |release|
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
      File.delete(tmp_link_name)
      {true, nil}
    end

    private def cleanup(releases_path : String, reserve_version : String?, keep_releases : Int32,
                        check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless lexists?(releases_path)

      releases = Dir.children(releases_path).select { |name| File.directory?(py_join(releases_path, name)) }
      releases.delete(reserve_version) if reserve_version
      keep = keep_releases < 0 ? 0 : keep_releases
      return {releases.size > keep, nil} if check_mode

      # getctime is st_ctime on Linux (a float in Python, so sub-second order
      # is real); ties keep os.listdir's own order, as Python's stable sort
      # does.
      ordered = releases.map_with_index { |name, index| {ctime_f(py_join(releases_path, name)), index, name} }
      ordered.sort! { |a, b| a[0] == b[0] ? a[1] <=> b[1] : b[0] <=> a[0] }

      changes = 0
      ordered.each_with_index do |entry, index|
        next if index < keep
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
