require "json"

module Krikri
  # The gather_facts ACTION's multi-module dispatch (FACTS_MODULES) runs
  # each listed module the way a normal task would - and the process
  # running that dispatch IS the fat plugin binary, which already has
  # every plugin compiled in (build.sh's build_fat_plugin splices all
  # plugins/*.cr sources into one multi-call binary, dispatched by
  # argv[0]-basename or by the daemon wire protocol through
  # `Krikri::FatPluginDispatch.call`). The gatherer cannot name that
  # generated dispatch table: it lives in `src/`, compiled into the main
  # krikri-playbook binary too (interpreter_missing_report), where no
  # plugin table exists. So the generated entry wires itself in HERE at
  # startup and the gatherer calls this indirection - nil (the main
  # binary, or a plugin built without the table) reports "unavailable"
  # and the gather books that module as failed instead of crashing.
  module InProcessModuleDispatch
    @@handler : Proc(String, JSON::Any, String?)?

    def self.handler=(handler : Proc(String, JSON::Any, String?)?) : Nil
      @@handler = handler
    end

    def self.available? : Bool
      !@@handler.nil?
    end

    # Runs the named module plugin with *config* in THIS process and
    # returns its result JSON, or nil when no dispatch table is wired in
    # (or the name is no plugin this binary carries).
    def self.call(name : String, config : JSON::Any) : String?
      handler = @@handler || return nil
      handler.call(name, config)
    end
  end
end
