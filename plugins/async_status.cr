#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/async_jobs"

module Krikri
  # async_status plugin - checks on a background job started by a task
  # with async:. Mirrors ansible-core 2.21.6's async_status ACTION
  # plugin (the base dict it seeds, its bool() coercion of
  # started/finished) wrapped around async_status.py (the job-file
  # lookup, its forced started/finished rules and non-dict crashes).
  class AsyncStatusPlugin < BasePlugin
    def execute : PluginResult
      # The jid is required for EVERY mode (live-verified vs 2.21.6: a
      # mode-only task fails the same way, and `jid: ""` is a GIVEN
      # empty string, not a missing one).
      jid = @params["jid"]?
      unless jid
        return missing_jid_result
      end

      base = AsyncJobs.dir_for(@params["_async_dir"]?)
      path = AsyncJobs.lookup_path(jid, base)
      cleanup_mode = @params["mode"]? == "cleanup"

      exists, raw_text = AsyncJobs.read_job_file(path)
      unless exists
        # async_status.py's not-found fail_json over the action's
        # seeded base dict: `results_file` in status mode, `erased`
        # in cleanup mode (live-verified vs 2.21.6, both shapes).
        return not_found_result(jid, path, cleanup_mode)
      end

      if cleanup_mode
        return cleanup_result(jid, path, base)
      end

      status_result(jid, path, raw_text)
    end

    private def missing_jid_result : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "missing required arguments: jid")
    end

    # The action plugin's seeded base dict, before the module result
    # merges over it: started/finished false, empty stream pairs, the
    # jid echo and the path key (`results_file` in status mode,
    # `erased` in cleanup mode; status mode seeds started true).
    private def base_dict(jid : String, path : String, cleanup_mode : Bool) : Hash(String, JSON::Any)
      merged = Hash(String, JSON::Any).new
      merged["started"] = JSON::Any.new(!cleanup_mode)
      merged["finished"] = JSON::Any.new(false)
      merged["stdout"] = JSON::Any.new("")
      merged["stderr"] = JSON::Any.new("")
      merged["stdout_lines"] = JSON.parse("[]")
      merged["stderr_lines"] = JSON.parse("[]")
      merged["ansible_job_id"] = JSON::Any.new(jid)
      merged[cleanup_mode ? "erased" : "results_file"] = JSON::Any.new(path)
      merged
    end

    private def base_order(cleanup_mode : Bool) : Array(String)
      %w[started finished stdout stderr stdout_lines stderr_lines ansible_job_id] +
        [cleanup_mode ? "erased" : "results_file"]
    end

    private def not_found_result(jid : String, path : String, cleanup_mode : Bool) : PluginResult
      # The module's fail_json carries started/finished True over the
      # seeded base (whose finished seed is False) - live-verified for
      # both modes and for traversal/absolute jids alike.
      result = PluginResult.new(changed: false, failed: true, msg: "could not find job")
      base = base_dict(jid, path, cleanup_mode)
      base["started"] = JSON::Any.new(true)
      base["finished"] = JSON::Any.new(true)
      base.each { |key, value| result.extra[key] = value }
      result.key_order = base_order(cleanup_mode) + %w[failed msg changed]
      result
    end

    private def cleanup_result(jid : String, path : String, base : String) : PluginResult
      # async_status.py unlinks the joined path with no error handling,
      # so a directory jid dies with the OS error verbatim (real:
      # "[Errno 21] Is a directory: '<path>'") over the seeded base.
      if File.directory?(path)
        return module_crash("[Errno 21] Is a directory: '#{path}'", jid, path, true)
      end
      # The same unguarded os.unlink runs AFTER the module's
      # os.path.exists gate, so a status file that vanishes between the
      # two - two hosts cleaning one job under `strategy: free` race here
      # on real, whose forks both pass the gate - dies with the OS error
      # verbatim over the seeded base dict (live-verified vs 2.21.6:
      # "[Errno 2] No such file or directory: '<path>'", started/finished
      # false), and one it cannot delete dies the same way with
      # "[Errno 13] Permission denied: '<path>'". Deleting the status
      # file first and crashing identically keeps that window's shapes
      # inside this engine's shape set; the krikri-only sidecar files
      # (args/launch wrapper/stderr) stay best-effort afterwards.
      begin
        File.delete(path)
      rescue File::NotFoundError
        return module_crash("[Errno 2] No such file or directory: '#{path}'", jid, path, true)
      rescue File::AccessDeniedError
        return module_crash("[Errno 13] Permission denied: '#{path}'", jid, path, true)
      end
      AsyncJobs.cleanup(jid, base)
      result = PluginResult.new(changed: false, failed: false)
      base_dict(jid, path, true).each { |key, value| result.extra[key] = value }
      result.key_order = base_order(true) + %w[failed changed]
      result
    end

    # AnsibleModule's uncaught-exception rebuild over the seeded base
    # dict: the crash brief, then the base keys in seed order (the
    # module's ansible_job_id/erased already sit in the seed), then
    # failed/changed, and the controller's appended msg last when the
    # crash carries one (live-verified registered orders).
    private def module_crash(detail : String, jid : String, path : String, cleanup_mode : Bool, extra_msg : String? = nil) : PluginResult
      result = PluginResult.module_crash(detail)
      base = base_dict(jid, path, cleanup_mode)
      base.each { |key, value| result.extra[key] = value }
      order = base_order(cleanup_mode) + %w[failed changed]
      if extra_msg
        result.extra["msg"] = JSON::Any.new(extra_msg)
        order << "msg"
      end
      result.key_order = order
      result
    end

    private def status_result(jid : String, path : String, raw_text : String) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      # async_status.py reads the job file as the module's own stdout:
      # an unparsable read (garbage, a directory, an empty file - the
      # "not written yet" case) exits with the seeded base dict alone,
      # started true / finished false, the controller backfilling
      # failed/changed false (live-verified vs 2.21.6).
      data = begin
        JSON.parse(raw_text)
      rescue
        nil
      end
      unless data
        result = PluginResult.new(changed: false, failed: false)
        base_dict(jid, path, false).each { |key, value| result.extra[key] = value }
        result.key_order = base_order(false) + %w[failed changed]
        return result
      end

      # A non-dict print reaches the module body only when the
      # controller's stdout filter could find a '{' line in it; the
      # rest dies at deserialization, whose result carries the printed
      # text as module_stdout (below). A dict is the normal path.
      unless data.as_h?
        unless AsyncJobs.module_stdout_unparsable?(raw_text)
          return module_crash(AsyncJobs.crash_detail(data), jid, path, false)
        end
        return deserialization_result(jid, path, raw_text)
      end

      file = data.as_h
      finished = AsyncJobs.module_finished?(data)
      started = AsyncJobs.module_started?(data)

      # The module returns the job file's dict merged over the action
      # base dict, with started/finished coerced bool() by the action
      # (never a schema warning - the coercion lands before the
      # controller validates), and - only when the file had no
      # `started` - ansible_job_id overwritten with the lookup jid.
      merged = base_dict(jid, path, false)
      merged["started"] = JSON::Any.new(started)
      merged["finished"] = JSON::Any.new(finished)
      unless file.has_key?("started")
        merged["ansible_job_id"] = JSON::Any.new(jid)
      end
      file.each do |key, value|
        next if %w[started finished].includes?(key)
        # With no `started` the module overwrites ansible_job_id AFTER
        # merging, so the file's own echo never survives (live-verified).
        next if key == "ansible_job_id" && !file.has_key?("started")
        merged[key] = value
      end

      # A REMOTE job's module stderr lives in a sidecar file, not in the
      # job JSON (issue #2122): its worker is a shell script, which
      # cannot fold a captured stream into the result the way
      # async_wrapper does, so the read folds it in here the same way
      # (`if stderr: result['stderr'] = stderr`), deriving stderr_lines
      # when the job file carries none of its own (issue #2973).
      if finished && AsyncJobs.valid_jid?(jid)
        if captured = AsyncJobs.read_module_stderr(jid)
          AsyncJobs.merge_module_stderr(merged, captured,
            preserve_lines: file.has_key?("stderr_lines"))
        end
      end

      # A non-string, non-null stdout/stderr with no *_lines companion
      # dies in the controller's own splitlines derivation with a bare
      # "Task failed: '<type>' object has no attribute 'splitlines'"
      # over a four-key result (live-verified vs 2.21.6) - before any
      # rc/failed verdict of the job file is even read.
      if (bad = AsyncJobs.splitlines_crash(file))
        return splitlines_crash_result(bad)
      end

      converted = convert_fields(file, merged)
      result = build_result(file, merged, converted)
      result
    end

    # The controller's field conversion over the merged dict
    # (UnifiedTaskResult.convert_field in 2.21.6): changed/failed/
    # finished are bools (bool(value), warning when the wire type was
    # not already bool), rc is an int (int(value): bool rides verbatim
    # as the bool itself, floats truncate, numeric strings parse,
    # anything else is replaced with None - each with its warning).
    # Conversion runs in merged-dict order, warnings accumulate in
    # that order, and each warning's one-line form rides the result's
    # warnings list while its full block prints to stderr via the
    # converted entries the executor emits. Returns the converted
    # verdicts the wire result must carry.
    private def convert_fields(file : Hash(String, JSON::Any), merged : Hash(String, JSON::Any)) : NamedTuple(changed: Bool, failed: Bool, rc_native: JSON::Any?, warnings: Array(JSON::Any), deprecations: Array(JSON::Any), conversion_obj: Hash(String, JSON::Any)) # ameba:disable Metrics/CyclomaticComplexity
      warnings = [] of JSON::Any
      deprecations = [] of JSON::Any
      conversion_obj = Hash(String, JSON::Any).new

      merged.each do |key, value|
        case key
        when "finished"
          # The action already coerced finished with bool(), but the
          # controller converts the FILE's own finished when both keys
          # are present - a forced bool (started missing or finished
          # missing) warns never (live-verified vs 2.21.6).
          if file.has_key?("started") && file.has_key?("finished") && !file["finished"].raw.nil? && !file["finished"].raw.is_a?(Bool)
            fval = file["finished"]
            text = conversion_warning("finished", fval, "bool")
            warnings << JSON::Any.new(text)
            conversion_obj[text] = fval
            merged[key] = JSON::Any.new(AsyncJobs.python_truthy?(fval))
          end
        when "changed", "failed"
          if value.raw.nil?
            # Optional field: None exports as the bool default false
            # through the changed/failed properties, finished null
            # stays absent-as-false via the action's bool() already
            # applied above - no warning either way.
            merged[key] = JSON::Any.new(false)
          elsif !value.raw.is_a?(Bool)
            text = conversion_warning(key, value, "bool")
            warnings << JSON::Any.new(text)
            conversion_obj[text] = value
            merged[key] = JSON::Any.new(AsyncJobs.python_truthy?(value))
          end
        when "rc"
          if (converted_rc = convert_rc(value))
            warnings << JSON::Any.new(converted_rc[0])
            conversion_obj[converted_rc[0]] = value
            merged[key] = converted_rc[1]
          end
        when "warnings"
          convert_warnings_field(value, warnings, conversion_obj)
        when "deprecations"
          convert_deprecations_field(value, warnings, deprecations, conversion_obj)
        end
      end

      # The verdicts the registered result exports: changed/failed are
      # the converted bools (a null failed is NO verdict, so rc --
      # converted -- decides, exactly the task-result property); a
      # missing failed with no rc reads False.
      changed_bool = merged["changed"]?.try(&.as_bool?) || false
      failed_bool = if file.has_key?("failed") && !file["failed"].raw.nil?
                      merged["failed"].as_bool
                    elsif merged.has_key?("rc")
                      rc_failed?(merged["rc"])
                    else
                      false
                    end

      rc_native = merged["rc"]? if file.has_key?("rc")
      {changed: changed_bool, failed: failed_bool, rc_native: rc_native,
       warnings: warnings, deprecations: deprecations, conversion_obj: conversion_obj}
    end

    # int(value) the way convert_field runs it: a bool rides verbatim
    # (isinstance(True, int) is True in Python, so no conversion and
    # no warning - it exports as the JSON bool), an int rides, a
    # float truncates toward zero, a string parses as a Python int
    # literal or is replaced with None, everything else is replaced.
    private def convert_rc(value : JSON::Any) : {String, JSON::Any}?
      case raw = value.raw
      when Bool, Int64
        nil
      when Float64
        {conversion_warning("rc", value, "int"), JSON::Any.new(raw.to_i64)}
      when String
        if (parsed = python_int_literal(raw))
          {conversion_warning("rc", value, "int"), JSON::Any.new(parsed)}
        else
          {conversion_warning_replaced("rc", value), JSON::Any.new(nil)}
        end
      else
        {conversion_warning_replaced("rc", value), JSON::Any.new(nil)}
      end
    end

    # Python int(str): optional surrounding whitespace, sign, digits
    # (underscores between digits allowed), nothing else.
    private def python_int_literal(text : String) : Int64?
      stripped = text.strip
      return nil if stripped.empty?
      body = stripped.gsub("_", "")
      return nil unless body =~ /\A[+-]?\d+\z/
      body.to_i64?
    end

    # Whether a converted rc fails the task: the property compares
    # the CONVERTED value natively (`rc != 0`), so the bool True and
    # any non-zero int fail, False and 0 pass, and a replaced None
    # never fails (the property's `rc is not None` guard).
    private def rc_failed?(rc : JSON::Any) : Bool
      case raw = rc.raw
      when Nil     then false
      when Bool    then raw
      when Int64   then raw != 0
      when Float64 then raw != 0.0
      else              true
      end
    end

    # _convert_warnings + convert_field's own warning, in order: a
    # falsy non-list (False/0/""/{}/0.0) discards silently inside the
    # func, then the field conversion warns "converted to list"; a
    # truthy non-list discards loudly first, then the same field
    # warning. A list stringifies each item at its place.
    private def convert_warnings_field(value : JSON::Any, warnings : Array(JSON::Any), conversion_obj : Hash(String, JSON::Any)) : Nil
      if (list = value.as_a?)
        list.each { |item| warnings << JSON::Any.new(AsyncJobs.python_str(item)) }
      elsif !value.raw.nil?
        if AsyncJobs.python_truthy?(value)
          warnings << JSON::Any.new("Task result `warnings` was #{AsyncJobs.type_name(value)} instead of list and has been discarded.")
        end
        text = conversion_warning("warnings", value, "list")
        warnings << JSON::Any.new(text)
        conversion_obj[text] = value
      end
      nil
    end

    # _convert_deprecations + convert_field: valid items become the
    # deprecation shape and print as deprecation blocks; a non-dict
    # item warns ('<type>' object has no attribute 'pop') and its raw
    # value is captured into the warnings list (stringified too, the
    # callback's rendering of the leftover); a dict item that fails
    # conversion warns, then dies hashing in the capture - the whole
    # field is replaced with None (warning) while the valid siblings
    # captured before it still export. The walk stops at the replaced
    # item, exactly where the capture raised.
    private def convert_deprecations_field(value : JSON::Any, warnings : Array(JSON::Any), deprecations : Array(JSON::Any), conversion_obj : Hash(String, JSON::Any)) : Nil
      if (list = value.as_a?)
        list.each do |item|
          entry, warning, raw_item = deprecation_entry(item)
          warnings << JSON::Any.new(warning) if warning
          if raw_item
            warnings << item
            warnings << JSON::Any.new(AsyncJobs.python_str(item))
          end
          case entry
          when JSON::Any
            deprecations << entry
          when :unhashable
            text = conversion_warning_replaced("deprecations", value)
            warnings << JSON::Any.new(text)
            conversion_obj[text] = value
            break
          end
        end
      elsif !value.raw.nil?
        if AsyncJobs.python_truthy?(value)
          warnings << JSON::Any.new("Task result `deprecations` was #{AsyncJobs.type_name(value)} instead of list and has been discarded.")
        end
        text = conversion_warning("deprecations", value, "list")
        warnings << JSON::Any.new(text)
        conversion_obj[text] = value
      end
      nil
    end

    # The one-line conversion warning text (the registered form).
    private def conversion_warning(key : String, value : JSON::Any, to_type : String) : String
      "Value for result key '#{key}' of type #{AsyncJobs.type_name(value)} was converted to #{to_type}."
    end

    private def conversion_warning_replaced(key : String, value : JSON::Any) : String
      "Value for result key '#{key}' of type #{AsyncJobs.type_name(value)} was replaced with None."
    end

    # The controller's bare splitlines crash shape: four keys only,
    # the detail verbatim (no Module/Action segment, live-verified).
    private def splitlines_crash_result(detail : String) : PluginResult
      result = PluginResult.new(changed: false, failed: true, msg: "Task failed: #{detail}")
      result.extra["_ansible_error_detail_plain"] = JSON::Any.new(detail)
      result.key_order = %w[failed msg changed]
      result
    end

    # The controller's module-deserialization failure: the printed job
    # text rides as module_stdout (leading newline and trailing
    # newline included, exactly as the module printed it) under the
    # seeded base dict, rc 0, and the [ERROR] chain's cause is the
    # deserialization text with its help sentence (live-verified).
    private def deserialization_result(jid : String, path : String, raw_text : String) : PluginResult
      result = PluginResult.new(changed: false, failed: true,
        msg: "Module result deserialization failed: No start of json char found")
      base_dict(jid, path, false).each { |key, value| result.extra[key] = value }
      result.extra["module_stdout"] = JSON::Any.new("\n#{raw_text}\n")
      result.extra["module_stderr"] = JSON::Any.new("")
      result.extra["rc"] = JSON::Any.new(0)
      result.extra["_ansible_action_level"] = JSON::Any.new(true)
      result.extra["_ansible_error_detail"] = JSON::Any.new("Action failed: Module result deserialization failed: No start of json char found")
      result.extra["_ansible_error_cause"] = JSON::Any.new("Module result deserialization failed: No start of json char found See stdout/stderr for the returned output.")
      result.key_order = base_order(false) + %w[failed msg module_stdout module_stderr rc changed]
      result
    end

    # Builds the wire result from the CONVERTED merged dict: every
    # key at its converted value and merged position, the failed
    # verdict carried as a real bool, msg synthesised the way the
    # task-result rebuild does it (a failed result with no truthy
    # msg - absent, null, empty, 0, False - gets
    # "Task failed: Module failed: Unknown error." appended after
    # changed in the registered shape; a truthy non-string msg rides
    # native), and a successful `changed` omitted from the wire when
    # the file never carried it (the controller backfills false at
    # register). A FAILED result carries changed:false in the wire
    # itself because UnifiedTaskResult exports it to the callback dump
    # and the controller's failed-result backfill skips it.
    # The is_module chain rides as the plain detail marker: real's
    # action result is rebuilt is_module=True once it failed, so its
    # block reads Module failed (live-verified vs 2.21.6).
    private def build_result(file : Hash(String, JSON::Any), merged : Hash(String, JSON::Any), converted : NamedTuple(changed: Bool, failed: Bool, rc_native: JSON::Any?, warnings: Array(JSON::Any), deprecations: Array(JSON::Any), conversion_obj: Hash(String, JSON::Any))) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      file_msg = file["msg"]?
      msg_str = file_msg.try(&.as_s?)
      failed = converted[:failed]
      omit_changed = !file.has_key?("changed") && !failed
      synthesized_msg = failed && !(file_msg && AsyncJobs.python_truthy?(file_msg))
      result = if file_msg && !file_msg.raw.nil? && !synthesized_msg
                 if msg_str
                   PluginResult.new(changed: converted[:changed], failed: failed,
                     msg: msg_str, include_empty_msg: true, omit_changed: omit_changed)
                 else
                   PluginResult.new(changed: converted[:changed], failed: failed,
                     msg: "", native_msg: file_msg, omit_changed: omit_changed)
                 end
               else
                 PluginResult.new(changed: converted[:changed], failed: failed,
                   omit_changed: omit_changed)
               end
      merged.each do |key, value|
        next if %w[changed failed msg stdout_lines stderr_lines warnings deprecations].includes?(key)
        # A replaced-with-None rc exports as absent: the int field is
        # optional and None is not exported (live-verified vs 2.21.6).
        next if key == "rc" && value.raw.nil?
        result.extra[key] = value
      end
      # The *_lines companions at their merged positions: the file's
      # own when carried, else the controller export derives them
      # from the (string) stream at export time - the same position.
      if file.has_key?("stdout_lines")
        result.extra["stdout_lines"] = file["stdout_lines"]
      elsif (stdout_str = merged["stdout"]?.try(&.as_s?))
        result.extra["stdout_lines"] =
          JSON.parse(PluginHelpers::AnsibleSplitlines.split(stdout_str).to_json)
      end
      if file.has_key?("stderr_lines")
        result.extra["stderr_lines"] = file["stderr_lines"]
      elsif (stderr_str = merged["stderr"]?.try(&.as_s?))
        result.extra["stderr_lines"] =
          JSON.parse(PluginHelpers::AnsibleSplitlines.split(stderr_str).to_json)
      end
      unless converted[:warnings].empty?
        result.extra["warnings"] = JSON::Any.new(converted[:warnings])
      end
      unless converted[:conversion_obj].empty?
        result.extra["_ansible_conversion_obj"] = JSON::Any.new(converted[:conversion_obj])
      end
      unless converted[:deprecations].empty?
        result.extra["deprecations"] = JSON::Any.new(converted[:deprecations])
        result.extra["_ansible_job_deprecations"] =
          JSON::Any.new(converted[:deprecations].map { |entry| JSON::Any.new(deprecation_display_text(entry)) })
      end
      # A deprecation entry whose block prints: the message with its
      # removal sentence, the way the callback formats it.
      order = base_order(false)
      file.each_key do |key|
        next if %w[started finished].includes?(key)
        order << key unless order.includes?(key)
      end
      order << "failed" unless order.includes?("failed")
      order << "changed" unless order.includes?("changed")
      if synthesized_msg
        result.extra["msg"] = JSON::Any.new("Task failed: Module failed: Unknown error.")
        order << "msg"
      end
      result.key_order = order
      if failed
        result.extra["_ansible_error_detail_plain"] =
          JSON::Any.new(msg_str && !msg_str.empty? ? msg_str : "Unknown error.")
      end
      result
    end

    # The callback's one-line rendering of a converted deprecation
    # entry: "<msg>. This feature will be removed ..." with the
    # version/date/collection fragments real's format adds (the
    # deprecator-derived ones only - a bare version/date with no
    # collection still reads "in the future").
    private def deprecation_display_text(entry : JSON::Any) : String
      msg = entry["msg"]?.try(&.as_s?) || ""
      collection = entry["collection_name"]?.try(&.as_s?)
      version = entry["version"]?.try(&.as_s?)
      date = entry["date"]?.try(&.as_s?)
      base = msg.sub(/\.+\z/, "")
      removal = if collection == "ansible.builtin"
                  if date
                    "This feature will be removed from the ansible-core API in a release after #{date}."
                  elsif version
                    "This feature will be removed from the ansible-core API version #{version}."
                  else
                    "This feature will be removed from the ansible-core API in a future release."
                  end
                elsif collection
                  if date
                    "This feature will be removed from collection '#{collection}' in a release after #{date}."
                  elsif version
                    "This feature will be removed from collection '#{collection}' version #{version}."
                  else
                    "This feature will be removed from collection '#{collection}' in a future release."
                  end
                else
                  "This feature will be removed in the future."
                end
      "#{base}. #{removal}"
    end

    # One deprecations item converted the way real's
    # _convert_deprecations rebuilds it: the item's collection_name
    # is popped and re-derived as a PluginInfo deprecator, msg is
    # popped into the Event, and the remaining keys must be valid
    # DeprecationSummary fields (date/version, both str-or-null) or
    # the constructor rejects the item. Returns the converted entry
    # (or :unhashable when the capture would die hashing the raw
    # dict), the exact invalid-item warning text, and whether the
    # raw item also rides the warnings list (the non-dict leftover).
    private def deprecation_entry(item : JSON::Any) : {JSON::Any | Symbol | Nil, String?, Bool} # ameba:disable Metrics/CyclomaticComplexity
      hash = item.as_h?
      unless hash
        return {nil, "Task result `deprecations` contained an invalid item: '#{AsyncJobs.type_name(item)}' object has no attribute 'pop'", true}
      end
      work = hash.dup
      collection_val = work.delete("collection_name")
      if collection_val
        unless collection_val.raw.is_a?(String) || collection_val.raw.nil?
          return {:unhashable, "Task result `deprecations` contained an invalid item: collection_name must be <class 'str'> instead of <class '#{AsyncJobs.type_name(collection_val)}'>", false}
        end
        if (cs = collection_val.as_s?)
          unless cs.split('.').size == 2 && cs.split('.').all? { |part| part =~ /\A[A-Za-z_][A-Za-z0-9_]*\z/ }
            return {:unhashable, "Task result `deprecations` contained an invalid item: collection_name must consist of two non-keyword identifiers separated by '.'", false}
          end
        end
        work["deprecator"] = deprecator_from_collection(collection_val)
      end
      msg_val = work.delete("msg")
      unless msg_val
        return {:unhashable, "Task result `deprecations` contained an invalid item: 'msg'", false}
      end
      unless msg_val.raw.is_a?(String)
        return {:unhashable, "Task result `deprecations` contained an invalid item: Event.msg must be <class 'str'> instead of <class '#{AsyncJobs.type_name(msg_val)}'>", false}
      end
      if (version = work["version"]?) && !version.raw.nil? && !version.raw.is_a?(String)
        return {:unhashable, "Task result `deprecations` contained an invalid item: DeprecationSummary.version must be <class 'str'> or <class 'NoneType'> instead of <class '#{AsyncJobs.type_name(version)}'>", false}
      end
      if (date = work["date"]?) && !date.raw.nil? && !date.raw.is_a?(String)
        return {:unhashable, "Task result `deprecations` contained an invalid item: DeprecationSummary.date must be <class 'str'> or <class 'NoneType'> instead of <class '#{AsyncJobs.type_name(date)}'>", false}
      end
      if (deprecator = work["deprecator"]?) && !deprecator.raw.nil? && !deprecator_from_collection?(deprecator)
        return {:unhashable, "Task result `deprecations` contained an invalid item: DeprecationSummary.deprecator must be <class 'NoneType'> or <class 'ansible.module_utils._internal._messages.PluginInfo'> instead of <class '#{AsyncJobs.type_name(deprecator)}'>", false}
      end
      extra = work.keys - %w[date version deprecator]
      unless extra.empty?
        return {:unhashable, "Task result `deprecations` contained an invalid item: DeprecationSummary.__init__() got an unexpected keyword argument '#{extra.first}'", false}
      end
      entry = Hash(String, JSON::Any).new
      entry["msg"] = msg_val
      entry["collection_name"] = collection_val || JSON::Any.new(nil)
      if work.has_key?("date") && !work["date"].raw.nil?
        entry["date"] = work["date"]
      else
        entry["version"] = work["version"]? || JSON::Any.new(nil)
      end
      entry["deprecator"] = work["deprecator"]? || JSON::Any.new(nil)
      {JSON::Any.new(entry), nil, false}
    end

    # deprecator_from_collection_name: a string collection becomes
    # the PluginInfo {resolved_name, type: null}; anything else is
    # left for the constructor's own type check to reject.
    private def deprecator_from_collection(collection : JSON::Any) : JSON::Any
      if (cs = collection.as_s?)
        JSON.parse({"resolved_name" => cs, "type" => nil}.to_json)
      else
        collection
      end
    end

    private def deprecator_from_collection?(value : JSON::Any) : Bool
      hash = value.as_h?
      return false unless hash
      hash.keys.all? { |k| k == "resolved_name" || k == "type" } &&
        hash["resolved_name"]?.try(&.raw.is_a?(String)) == true
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::AsyncStatusPlugin.new(config)
plugin.run
