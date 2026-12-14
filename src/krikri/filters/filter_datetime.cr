require "json"
require "time"

module Krikri
  module VariableSubstitutor
    # Datetime filter support (to_datetime's tagged-epoch representation and
    # its parse helper)
    class FilterEngine
      DATETIME_TAG  = "__crystal_datetime__"
      TIMEDELTA_TAG = "__crystal_timedelta__"

      private def parse_to_datetime(value : JSON::Any, format : String) : JSON::Any
        text = as_string(value)
        time = Time.parse(text, format, Time::Location::UTC) rescue nil
        unless time
          # datetime.strptime's ValueError, which ansible surfaces as the
          # to_datetime filter plugin's own failure. Swallowing it made a
          # value real rejects parse nowhere, moving the error to the next
          # filter in the chain (issue #2766).
          raise "time data '#{text}' does not match format '#{format}'"
        end
        JSON::Any.new({DATETIME_TAG => JSON::Any.new(time.to_unix.to_i64)})
      end
    end
  end
end
