require "./lookup_failure_origin"
require "../python_lookup_runner"
require "../task_executor/result_display"

module Krikri
  # ansible-core's _invoke_lookup applies errors= to ANY exception out of a
  # plugin's run(), so it is decided once per dispatch, not per plugin.
  module LookupErrorsOption
    # Only a run() failure is worded this way: "failed to load" and "was not
    # found" come from the plugin loader, which errors= never reaches.
    RUN_FAILURE = /\AThe lookup plugin '[^']+' failed(?:: (.*)|\.)\z/m

    # Whether *errors* (compared exactly, as ansible does: anything else is
    # strict) makes the lookup carry on past *ex*; warns for 'warn'.
    # *plugin* is the name as the playbook spelled it.
    #
    # A failure that already left one lookup is a nested one (from a term, a
    # keyword, a templated value or a file): ansible lets no enclosing
    # lookup's errors= rescue it.
    def self.swallows?(plugin : String, errors : String?, ex : Exception) : Bool
      return false unless origin = ex.as?(LookupFailureOrigin)
      return false if origin.left_a_lookup?
      return false unless match = ex.message.try(&.match(RUN_FAILURE))
      unless errors == "warn" || errors == "ignore"
        origin.left_a_lookup = true
        return false
      end
      warn(plugin, match[1]?, ex) if errors == "warn"
      true
    end

    private def self.warn(plugin : String, detail : String?, ex : Exception) : Nil
      message = "An error occurred while running the lookup plugin '#{plugin}'"
      text = detail ? "#{message}: #{detail}" : "#{message}."
      # A cause ansible cannot fold into the line gets its own record.
      if detail && ex.is_a?(PythonLookupRunner::LookupUnavailableError) && ex.chained?
        text = "#{text}\n\n#{message}.\n\n<<< caused by >>>\n\n#{detail}"
      end
      ResultDisplay.emit_display_warning(text)
    end
  end
end
