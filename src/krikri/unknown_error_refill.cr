require "json"

module Krikri
  # ansible-core 2.21 normalizes EVERY failed task result through a captured
  # ErrorSummary built with `str(msg or 'Unknown error.')` and then refills a
  # still-Python-falsy msg from that event (`UnifiedTaskResult.__post_init__`
  # plus `_create_from_exception` in `_internal/_task.py`). The visible
  # result: a failed task whose msg is absent, None, false, 0/0.0, "" or an
  # empty container reports
  #
  #   {"msg": "Task failed: Action failed: Unknown error."}
  #
  # - "Module failed." instead when a module produced the result, since
  # UnifiedTaskResult's captured-error wording follows its is_module flag.
  # Live-verified vs 2.21.6 for every falsy shape on `fail:` and a library
  # module's `fail_json(msg="")`; 2.19.11 kept the native falsy value, which
  # is what krikri pinned before the 2.21 parity bump.
  #
  # The refill belongs AFTER failed_when: a verdict of false un-fails the
  # task, and real then registers the original falsy msg with
  # failed_when_suppressed_exception instead (live-verified vs 2.21.6). The
  # bare detail rides `_ansible_error_detail_plain` so ResultDisplay rebuilds
  # the same Action-failed/Module-failed chain it already builds for assert's
  # empty fail_msg.
  #
  # Python truthiness of a result value - the test real's `msg or ...`
  # applies. A twin of Krikri.python_falsy? (variable_substitutor.cr,
  # which this leaf file cannot require without dragging in the whole
  # Jinja engine).
  private def self.falsy_value?(value : JSON::Any) : Bool
    case raw = value.raw
    when Nil          then true
    when Bool         then !raw
    when Int64, Int32 then raw == 0
    when Float64      then raw == 0.0
    when String       then raw.empty?
    when Array        then raw.empty?
    when Hash         then raw.empty?
    else                   false
    end
  end

  # Public (a module-level helper, like ResultShape's) only so the unit suite
  # can pin every falsy shape without spawning a playbook.
  def self.unknown_error_refill(result : JSON::Any, action_level : Bool) : JSON::Any
    hash = result.as_h?
    return result unless hash
    return result unless hash["failed"]?.try(&.as_bool?) == true
    # An ABSENT msg is falsy too (UnifiedTaskResult's field defaults to "").
    msg_value = hash["msg"]?
    return result if msg_value && !falsy_value?(msg_value)
    segment = action_level ? "Action" : "Module"
    hash["msg"] = JSON::Any.new("Task failed: #{segment} failed: Unknown error.")
    hash["_ansible_error_detail_plain"] = JSON::Any.new("Unknown error.")
    JSON::Any.new(hash)
  end
end
