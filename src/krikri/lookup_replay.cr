require "krikri-jinja/krikri_jinja"

module Krikri
  # Lets a strict undefined probe and the render behind it share lookup
  # calls: a lookup runs once, in the probe, and the render is handed the
  # same result. Without it a probe ahead of a `pipe` lookup would run the
  # command twice.
  class LookupReplay
    alias Outcome = KrikriJinja::AnyValue | Exception

    @@current = {} of Fiber => LookupReplay

    property? replaying : Bool = false
    # A lookup's own nested lookups are part of its result, not calls the
    # replay will see again.
    @depth = 0
    @outcomes = {} of String => Deque(Outcome)

    # Runs the block with a recording in place on this fiber.
    def self.scope(& : LookupReplay ->)
      outer = @@current[Fiber.current]?
      replay = new
      @@current[Fiber.current] = replay
      begin
        yield replay
      ensure
        if outer
          @@current[Fiber.current] = outer
        else
          @@current.delete(Fiber.current)
        end
      end
    end

    # The engine's lookup()/query()/q() calls pass through here.
    def self.call(function : String, args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue),
                  &block : -> KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      replay = @@current[Fiber.current]?
      return yield unless replay
      replay.call(function, args, kwargs, &block)
    end

    def call(function : String, args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue),
             & : -> KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      return yield if @depth > 0
      key = String.build do |io|
        io << function
        args.each { |arg| io << '\0' << describe(arg) }
        kwargs.each { |name, value| io << '\0' << name << '=' << describe(value) }
      end
      if replaying? && (recorded = @outcomes[key]?.try(&.shift?))
        raise recorded if recorded.is_a?(Exception)
        return recorded
      end
      @depth += 1
      begin
        result = yield
        remember(key, result)
        result
      rescue ex
        remember(key, ex)
        raise ex
      ensure
        @depth -= 1
      end
    end

    private def remember(key : String, outcome : Outcome) : Nil
      (@outcomes[key] ||= Deque(Outcome).new) << outcome unless replaying?
    end

    private def describe(value : KrikriJinja::AnyValue) : String
      return "undefined" if value.raw.is_a?(KrikriJinja::Undefined)
      KrikriJinja.to_json_any(value).to_json
    rescue
      # The key must never be what fails a lookup.
      value.raw.class.name
    end
  end
end
