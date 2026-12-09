module Krikri
  # ansible-core's one wording for a FILTER or TEST plugin that was loaded
  # and ran but raised: "The <kind> plugin '<name>' failed: <cause>". It
  # is a plugin wrapper, so it never carries a python exception type
  # ("ValueError: ...") and the name is whatever the loader resolved the
  # plugin as - the bare spelling for a role-local plugin, an FQCN for a
  # builtin or collection one.
  #
  # Every emitter goes through here because the shape kept being
  # re-derived at each new call site: the python-plugin wrappers shipped
  # their own "custom filter '<name>' failed:" that one caller re-worded
  # (issue #2483), and the builtins' wrappers spelled the same sentence
  # out by hand in a dozen places. A caller that has a plugin's own text
  # (ansible's wording for a specific failure, e.g. "#{name} input must be
  # a text type") passes it as the detail.
  module PluginFailure
    extend self

    def message(kind : String, name : String, detail : String) : String
      "The #{kind} plugin '#{name}' failed: #{detail}"
    end
  end
end
