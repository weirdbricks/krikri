require "json"
require "krikri-jinja/krikri_jinja"
require "./python_lookup_runner"

module Krikri
  # Controller-side state handed to the krikri-jinja registrations that need
  # Krikri's own variable scope, which the engine cannot know about on its
  # own. Passed through the shard's host-context hook so a registration can
  # resolve `{{ some_registered_var is failed }}`-style tests (and lookups)
  # against the same scope the rest of the engine uses.
  class JinjaHostContext < KrikriJinja::HostContext
    getter vars : Hash(String, JSON::Any)

    # *whole_scope_source* materializes the stored names a template render
    # left unprepared because its AST only reaches them by string. Real
    # ansible-core templates a variable only where it is read, so the render
    # must not prepare them; a reader that can touch any stored name (a
    # lookup plugin, a nested template) gets them through #all_vars.
    def initialize(@vars : Hash(String, JSON::Any),
                   @whole_scope_source : Proc(Hash(String, JSON::Any))? = nil)
    end

    # The whole stored scope, readying the names this render left
    # unprepared - for a consumer that can reach any of them, never for the
    # render itself (issue #2945).
    def all_vars : Hash(String, JSON::Any)
      if source = @whole_scope_source
        source.call
      else
        @vars
      end
    end

    # Ansible hands a lookup plugin the whole variable scope plus the
    # `omit` sentinel; a role-local `lookup_plugins/*.py` reads both.
    def lookup_variables : Hash(String, JSON::Any)
      result = all_vars.dup
      result["omit"] = JSON::Any.new(Krikri::OMIT_SENTINEL)
      result
    end

    # The registered result named by a test's first argument, or nil when the
    # name is missing or does not hold a module result.
    def registered(name : String) : JSON::Any?
      entry = @vars[name]? || all_vars[name]?
      return nil unless entry
      if hash = entry.as_h?
        JSON::Any.new(hash)
      else
        entry
      end
    end
  end
end
