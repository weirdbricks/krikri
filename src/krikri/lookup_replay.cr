require "json"
require "krikri-jinja/krikri_jinja"

module Krikri
  # Lets one evaluation of an expression share lookup calls with the
  # probes and repeated passes behind it: a lookup runs once and later
  # passes replay its recorded outcome. Scopes and marks keep that sharing
  # inside one host/item/attempt evaluation, and a variable whose value is
  # a template reuses the lookup outcomes of its first render across the
  # passes that read it again.
  class LookupReplay
    class Entry
      getter key : String
      getter signature : String?
      getter any_value : KrikriJinja::AnyValue?
      getter text : String?
      getter? list_form : Bool
      getter exception : Exception?

      def initialize(@key : String, @any_value : KrikriJinja::AnyValue? = nil,
                     @text : String? = nil, @list_form : Bool = false,
                     @exception : Exception? = nil, @signature : String? = nil)
      end
    end

    @@current = {} of Fiber => LookupReplay

    @replaying = false
    @cursor = 0
    @entries = [] of Entry
    # A lookup's own nested lookups are part of its result, not calls the
    # replay will see again.
    @depth = 0
    # The hand-rolled evaluator works on expression text rather than
    # evaluated arguments; while it evaluates one subexpression the key is
    # that expression (or variable) so its recorded outcome matches the
    # engine's replay of the same subexpression.
    @key_override : String? = nil
    # Start index of the outcomes recorded for each variable template, so
    # every re-render of that variable within the scope replays them.
    @variable_marks = {} of String => Int32

    # Runs the block with a recording in place on this fiber. A nested
    # scope shares the outer recording so a subexpression's replay still
    # sees the surrounding evaluation's results.
    def self.scope(& : LookupReplay ->)
      if outer = @@current[Fiber.current]?
        return yield outer
      end
      replay = new
      @@current[Fiber.current] = replay
      begin
        yield replay
      ensure
        @@current.delete(Fiber.current)
      end
    end

    def self.current : LookupReplay?
      @@current[Fiber.current]?
    end

    def self.mark : Int32?
      @@current[Fiber.current]?.try(&.mark)
    end

    def self.advanced_since?(mark : Int32?) : Bool
      if mark && (replay = @@current[Fiber.current]?)
        replay.advanced_since?(mark)
      else
        false
      end
    end

    def self.replaying_from(mark : Int32?, & : ->) : Nil
      if mark && (replay = @@current[Fiber.current]?)
        replay.replay_from(mark) { yield }
        return
      end
      yield
      nil
    end

    def self.call(function : String, args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue),
                  &block : -> KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      replay = @@current[Fiber.current]?
      return yield unless replay
      replay.call(function, args, kwargs, &block)
    end

    # Re-renders a variable's template under a shared key: the first render
    # records its lookup outcomes and every later render replays them.
    def self.with_variable(vars : Hash(String, JSON::Any), raw : String, & : -> T) : T forall T
      replay = @@current[Fiber.current]?
      return yield unless replay
      replay.with_variable(vars, raw) { yield }
    end

    def mark : Int32
      @replaying ? @cursor : @entries.size
    end

    def advanced_since?(mark : Int32?) : Bool
      return false unless mark
      self.mark != mark
    end

    # Runs the block reading the outcomes recorded since *mark*, so the
    # same expression evaluation can be repeated without running its
    # lookups again.
    def replay_from(mark : Int32, & : ->) : Nil
      previous_replaying = @replaying
      previous_cursor = @cursor
      @replaying = true
      @cursor = mark
      begin
        yield
      ensure
        @replaying = previous_replaying
        @cursor = previous_cursor
      end
      nil
    end

    def key_override : String?
      @key_override
    end

    def with_key(key : String, & : -> T) : T forall T
      previous = @key_override
      @key_override = key
      begin
        yield
      ensure
        @key_override = previous
      end
    end

    def with_variable(vars : Hash(String, JSON::Any), raw : String, & : -> T) : T forall T
      key = "var\0#{vars.object_id}\0#{raw}"
      if site = @variable_marks[key]?
        box = Array(T).new(1)
        replay_from(site) { box << with_key(key) { yield } }
        return box[0]
      end
      start = @entries.size
      @variable_marks[key] = start
      begin
        result = with_key(key) { yield }
        result
      rescue ex
        @variable_marks.delete(key)
        raise ex
      ensure
        @variable_marks.delete(key) if @entries.size == start
      end
    end

    # The hand-rolled evaluator's equivalent of #call: records the rendered
    # text and its list-form flag, or replays a recorded outcome. The block
    # returns {text, list_form}.
    def hand_rolled_call(& : -> Tuple(String, Bool)) : Tuple(String, Bool)
      key = @key_override
      return yield unless key
      return yield if @depth > 0
      if @replaying
        if @cursor < @entries.size && @entries[@cursor].key == key
          entry = @entries[@cursor]
          @cursor += 1
          if ex = entry.exception
            raise ex
          end
          if value = entry.any_value
            return text_for(value)
          end
          return {entry.text || "", entry.list_form?}
        end
        result = invoke_hand_rolled(key) { yield }
        record_success(Entry.new(key, text: result[0], list_form: result[1]))
        return result
      end
      result = invoke_hand_rolled(key) { yield }
      record_success(Entry.new(key, text: result[0], list_form: result[1]))
      result
    end

    private def invoke_hand_rolled(key : String, & : -> Tuple(String, Bool)) : Tuple(String, Bool)
      @depth += 1
      begin
        yield
      rescue ex
        record_exception(Entry.new(key, exception: ex))
        raise ex
      ensure
        @depth -= 1
      end
    end

    def call(function : String, args : Array(KrikriJinja::AnyValue), kwargs : Hash(String, KrikriJinja::AnyValue),
             & : -> KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      return yield if @depth > 0
      signature = build_key(function, args, kwargs)
      key = @key_override || signature
      if @replaying
        if @cursor < @entries.size
          entry = @entries[@cursor]
          if entry.key == key || (entry.signature && entry.signature == signature)
            @cursor += 1
            if ex = entry.exception
              raise ex
            end
            if value = entry.any_value
              return value
            end
            return engine_value(entry)
          end
        end
        result = invoke_engine(key, signature) { yield }
        record_success(Entry.new(key, any_value: result, signature: signature))
        return result
      end
      result = invoke_engine(key, signature) { yield }
      record_success(Entry.new(key, any_value: result, signature: signature))
      result
    end

    private def invoke_engine(key : String, signature : String, & : -> KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      @depth += 1
      begin
        yield
      rescue ex
        record_exception(Entry.new(key, exception: ex, signature: signature))
        raise ex
      ensure
        @depth -= 1
      end
    end

    private def record_success(entry : Entry) : Nil
      if @replaying
        return if @cursor < @entries.size
        @entries << entry
        @cursor += 1
      else
        @entries << entry
      end
    end

    private def record_exception(entry : Entry) : Nil
      record_success(entry)
    end

    private def engine_value(entry : Entry) : KrikriJinja::AnyValue
      text = entry.text || ""
      if entry.list_form?
        begin
          parsed = JSON.parse(text)
          return KrikriJinja.from_json_any(parsed)
        rescue JSON::ParseException
        end
      end
      KrikriJinja::AnyValue.new(text)
    end

    private def text_for(value : KrikriJinja::AnyValue) : Tuple(String, Bool)
      case raw = value.raw
      when String                 then {raw, false}
      when Array, Hash            then {KrikriJinja.to_json_any(value).to_json, true}
      when KrikriJinja::Undefined then {"undefined", false}
      else                             {KrikriJinja.stringify(value), false}
      end
    end

    private def build_key(function : String, args : Array(KrikriJinja::AnyValue),
                          kwargs : Hash(String, KrikriJinja::AnyValue)) : String
      String.build do |io|
        io << function
        args.each { |arg| io << '\0' << describe(arg) }
        kwargs.each { |name, value| io << '\0' << name << '=' << describe(value) }
      end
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
