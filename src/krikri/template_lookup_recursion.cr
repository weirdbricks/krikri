module Krikri
  # Shared depth guard for the `lookup('template', ...)` recursion path.
  # Both template lookup implementations (the hand-rolled evaluator's
  # lookups/lookup_file.cr and the krikri-jinja engine's
  # krikri_jinja_lookups.cr) can render a template that looks itself up
  # again; ansible-core has no cycle guard there either and CPython's
  # recursion limit trips with "Recursive loop detected in template:
  # maximum recursion depth exceeded" (live-verified vs 2.21.6, RC-005).
  # Without the guard krikri blew the Crystal stack (Stack overflow, exit
  # 11); with it the lookup raises this Error at MAX_DEPTH nesting levels
  # and the task fails cleanly through the ordinary arg-finalization chain,
  # Origin pointing at the template file (the same stanza shape a
  # template lookup's strict-undefined failure already uses).
  module TemplateLookupRecursion
    MESSAGE = "Recursive loop detected in template: maximum recursion depth exceeded"
    # Internal wire text carried through the engine's TemplateError wrapping;
    # distinct from MESSAGE so the engine's own TemplateRecursionError (same
    # MESSAGE) is never mistaken for a template lookup recursion.
    MARKER    = "#{MESSAGE} (template lookup guard)"
    MAX_DEPTH = 50
    @@depths = {} of Fiber => Int32

    class Error < Exception
      def initialize(message : String)
        super(message)
      end
    end

    def self.with_guard(& : -> T) : T forall T
      fiber = Fiber.current
      depth = (@@depths[fiber]? || 0) + 1
      if depth > MAX_DEPTH
        raise Error.new(MARKER)
      end
      @@depths[fiber] = depth
      begin
        yield
      ensure
        if depth <= 1
          @@depths.delete(fiber)
        else
          @@depths[fiber] = depth - 1
        end
      end
    end
  end
end
