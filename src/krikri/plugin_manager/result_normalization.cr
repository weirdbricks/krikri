require "../plugin_manager"

module Krikri
  class PluginManager
    # Same interpretation `execute_remote_plugin` already applies to a
    # single task's raw SSH result - exit code wins first (a nonzero exit
    # means the plugin crashed or couldn't run at all, so its stdout, if
    # any, isn't trustworthy JSON), otherwise the plugin's own stdout is
    # parsed as its authoritative result. Exposed so TaskExecutor's batch
    # path interprets each step's captured result exactly the same way,
    # instead of re-deriving this logic.
    def self.interpret_remote_result(exit_code : Int32, stdout : String, stderr : String) : JSON::Any
      if exit_code != 0
        failure = {
          "changed"             => false,
          "failed"              => true,
          "msg"                 => "Plugin execution failed on remote",
          "stdout"              => stdout,
          "stderr"              => stderr,
          "_connection_failure" => true,
        }
        # A nonzero exit whose stderr names the SSH transport itself (ssh
        # never reached or never authenticated to the host) is
        # UNREACHABLE in Ansible, not a failed task - TaskExecutor's
        # facts/task booking paths check this marker and book the host
        # exactly like the pre-run unreachable pass does. A remote plugin
        # crash also arrives here nonzero, but its stderr names the
        # remote failure (a loader error, a traceback), never one of
        # SSHManager.connection_level_failure?'s transport-only shapes,
        # so it keeps the generic failed-task booking.
        failure["unreachable"] = true if SSHManager.connection_level_failure?(exit_code, stderr, stdout)
        return JSON.parse(failure.to_json)
      end

      begin
        normalize_module_result(BigJson.parse(stdout, escape_user_strings: true))
      rescue JSON::ParseException
        JSON.parse({
          "changed"             => false,
          "failed"              => true,
          "msg"                 => "Failed to parse plugin output from remote",
          "stdout"              => stdout,
          "stderr"              => stderr,
          "_connection_failure" => true,
        }.to_json)
      end
    end

    # Controller-side result normalization - Ansible's own
    # task_executor._execute_internal pass, applied to every module
    # result before register:/when:/display ever see it: a module wire
    # result only carries `failed` when the module called fail_json (a
    # successful exit_json never emits the key), so the controller
    # backfills it - `failed: true` when a nonzero rc says so, `false`
    # otherwise - and backfills `changed: false` when the module
    # omitted it. (Live-verified against 2.19.4: a registered command
    # result carries "failed": false even though command.py's
    # exit_json never passes it; the ad-hoc JSON dump still omits it
    # because the CALLBACK pipeline strips failed/skipped from the
    # display copy - ResultDisplay.adhoc_result_json mirrors that
    # strip.) Applied where module wire results are parsed: the local
    # spawn, the remote one-shot/batch interpretation, and the daemon
    # response (via execute_remote_plugin's transport wrap).
    def self.normalize_module_result(result : JSON::Any) : JSON::Any
      hash = result.as_h? || return result

      # Module warnings are NOT part of the module's wire dict in the
      # registered result: Ansible 2.19.11 (live-verified: user create with a
      # warning, systemd with enabled:) registers ... ansible_facts,
      # failed, warnings - the executor backfills failed (and changed)
      # onto the wire dict and the module's warnings land AFTER that
      # backfill. krikri's plugins emit warnings in the wire, so pull it
      # out and re-append it after the failed/changed backfill.
      warnings = hash.delete("warnings")
      # `deprecations` gets the same treatment, for the same reason: the
      # controller appends its collected deprecations AFTER the failed
      # backfill (e.g. kop_storage's ansible.posix.mount registers ...,
      # fstype, failed, deprecations on real, while a wire-side
      # deprecations lands before the backfilled failed key here).
      deprecations = hash.delete("deprecations")

      unless hash.has_key?("failed")
        rc_value = hash["rc"]?
        rc = rc_value.try(&.as_i?) || rc_value.try(&.as_s?).try(&.to_i?)
        hash["failed"] = JSON::Any.new(!(rc.nil? || rc == 0))
      end
      # A FAILED result with no `changed` key is the real controller-side
      # exception shape ({failed, msg} only - see PluginResult#to_json's
      # omit_changed); backfilling it with changed: false here would
      # turn a registered variable's undefined `changed` into a defined
      # one, diverging from Ansible's failure surface. Modules whose
      # exit_json passes no changed (ping/getent/wait_for/...) get it
      # backfilled here on success exactly like Ansible's task executor;
      # the deliberate no-changed failures skip that.
      if !hash.has_key?("changed") && !hash["failed"].as_bool?
        hash["changed"] = JSON::Any.new(false)
      end

      scrub_module_exception!(hash)

      hash["warnings"] = warnings if warnings
      if deprecations
        hash["deprecations"] = normalize_deprecation_entries(deprecations)
      end

      JSON::Any.new(hash)
    end

    # Ansible's controller converts every non-DeprecationSummary wire
    # `deprecations` entry through _convert_deprecations, then projects each
    # through deprecation_summary: msg first, collection_name, version (or
    # date), and the serialized deprecator last. A wire entry that names only
    # a collection gets that collection as its deprecator; one with neither
    # collection_name nor deprecator projects both as null. Entries that
    # already carry a valid deprecator (native plugins, or the module shim's
    # normalized result entries) pass through unchanged, so re-normalizing is
    # idempotent.
    private def self.normalize_deprecation_entries(value : JSON::Any) : JSON::Any
      list = value.as_a? || return value
      JSON::Any.new(list.map { |entry| normalize_deprecation_entry(entry) })
    end

    private def self.normalize_deprecation_entry(entry : JSON::Any) : JSON::Any
      hash = entry.as_h? || return entry
      msg = hash["msg"]? || return entry
      collection, deprecator = project_deprecator(hash)

      projected = Hash(String, JSON::Any).new
      projected["msg"] = msg
      projected["collection_name"] = collection ? JSON::Any.new(collection) : JSON::Any.new(nil)
      if date = truthy_date(hash["date"]?)
        projected["date"] = date
      else
        projected["version"] = hash["version"]? || JSON::Any.new(nil)
      end
      projected["deprecator"] = deprecator || JSON::Any.new(nil)
      JSON::Any.new(projected)
    end

    private def self.project_deprecator(hash : Hash(String, JSON::Any)) : {String?, JSON::Any?}
      existing = existing_valid_deprecator(hash["deprecator"]?)
      raw_collection = hash["collection_name"]?
      collection_val = raw_collection.try(&.as_s?)
      collection_present = hash.has_key?("collection_name")

      if existing
        collection = if collection_present && collection_val && !collection_val.empty?
                       collection_val
                     else
                       deprecator_collection_name(existing)
                     end
        return {collection, existing}
      end

      if collection_present && collection_val && !collection_val.empty?
        deprecator = JSON::Any.new({
          "resolved_name" => JSON::Any.new(collection_val),
          "type"          => JSON::Any.new(nil),
        })
        return {collection_val, deprecator}
      end

      {nil, nil}
    end

    private def self.truthy_date(value : JSON::Any?) : JSON::Any?
      text = value.try(&.as_s?)
      return nil if text.nil? || text.empty?
      value
    end

    private def self.existing_valid_deprecator(value : JSON::Any?) : JSON::Any?
      hash = value.try(&.as_h?) || return nil
      return nil unless hash.has_key?("resolved_name") || hash.has_key?("type")
      value
    end

    private def self.deprecator_collection_name(deprecator : JSON::Any) : String?
      hash = deprecator.as_h?
      return nil unless hash
      resolved = hash["resolved_name"]?.try(&.as_s?)
      return nil if resolved.nil? || resolved.empty?
      parts = resolved.split('.')
      parts[0, parts.size < 2 ? parts.size : 2].join('.')
    end

    # A module's caught exception, as ansible-core 2.21 registers it.
    #
    # fail_json(exception=ex) no longer puts the exception's text in the
    # result: the module sends a message-chain event and the CONTROLLER
    # projects that to the literal "(traceback unavailable)" for every
    # result key, unless DISPLAY_TRACEBACK asks for a traceback
    # (ansible/_internal/_templating/_transform.py's error_summary). The
    # cause chain still reaches the [ERROR] block, which composes its
    # "<msg>: <exception text>" line from the event. A `stat:` on a path
    # whose component is a file, or a `file:/copy:/template:` whose chown
    # is refused, registered krikri's OSError text where real registers the
    # placeholder (issue #2671).
    #
    # krikri's plugins hand the text over under `exception` - the key real
    # fail_json names it by - so scrub it once here, at the single point
    # every module result passes through. The value is replaced IN PLACE so
    # the key order the plugin registered survives, and the text moves to
    # the display-only `_ansible_error_exception` key ResultDisplay
    # composes the block from (register:/when: never see an `_ansible_*`
    # key - the executor strips them).
    private def self.scrub_module_exception!(hash : Hash(String, JSON::Any)) : Nil
      return unless hash["failed"]?.try(&.as_bool?)
      detail = hash["exception"]?.try(&.as_s?) || return
      return if detail.empty? || detail == "(traceback unavailable)"

      hash["_ansible_error_exception"] = JSON::Any.new(detail)
      hash["exception"] = JSON::Any.new("(traceback unavailable)")
    end
  end
end
