require "json"

module Krikri
  # community.general's merge_variables lookup (the release krikri pins,
  # 12.5.0), shared by the hand-rolled evaluator and krikri-jinja. Values
  # stay JSON::Any so each engine hands in its own variable scope; each wraps
  # an Error as "The lookup plugin 'community.general.merge_variables'
  # failed: <message>".
  #
  # The plugin collects every variable name matching the pattern(s), sorts
  # them, and merges their values in that order. It refuses any value that is
  # not a list or a dict, and refuses a sequence that mixes the two kinds -
  # both checks fail the task in real (issue #2763) where krikri merged
  # whatever it found.
  module MergeVariablesLookup
    class Error < Exception
    end

    # *vars* is the whole variable scope, *patterns* the term list and
    # *initial* the already-rendered initial_value (nil when absent, as is a
    # JSON null: real's get_option returns None for both). The result is nil
    # when nothing matched and no initial value was given.
    def self.evaluate(vars : Hash(String, JSON::Any), patterns : Array(String),
                      pattern_type : String, initial : JSON::Any?) : JSON::Any?
      initial = nil if initial.try { |value| value.raw.nil? }
      # Real verifies the initial value's type BEFORE walking the matches, so
      # a bad initial_value fails even when no variable matches.
      previous_type = initial.try { |value| verify_and_get_type(value) }
      result = initial

      vars.keys.select { |name| matches?(name, pattern_type, patterns) }.sort!.each do |name|
        value = vars[name]
        type = verify_and_get_type(value)
        if previous_type.nil?
          previous_type = type
        elsif previous_type != type
          raise Error.new("Unable to merge, not all variables are of the same type")
        end
        if result.nil?
          # Without an initial value the first match seeds the result, which
          # real does without merging it (merger.merge needs a left side).
          result = value
        else
          result = combine(result, value)
        end
      end

      result
    end

    private def self.verify_and_get_type(value : JSON::Any) : String
      case value.raw
      when Array then "list"
      when Hash  then "dict"
      else
        raise Error.new("Not supported type detected, variable must be a list or a dict: '#{python_str(value)}'")
      end
    end

    # Python's str() for the values a rejected initial_value or variable can
    # hold, so the message quotes the value the way real formats it ('0',
    # 'abc', 'True', 'None').
    private def self.python_str(value : JSON::Any) : String
      case raw = value.raw
      when String then raw
      when Nil    then "None"
      when Bool   then raw ? "True" : "False"
      else             raw.to_s
      end
    end

    private def self.matches?(name : String, pattern_type : String, patterns : Array(String)) : Bool
      patterns.any? do |pattern|
        case pattern_type
        when "prefix" then name.starts_with?(pattern)
        when "suffix" then name.ends_with?(pattern)
        else               name.matches?(Regex.new(pattern))
        end
      end
    end

    # One merge step: dict+dict deep-merges (later wins on scalar collisions),
    # list+list concatenates, anything else the later value replaces - the
    # real plugin's default merge shape.
    private def self.combine(current : JSON::Any, value : JSON::Any) : JSON::Any
      current_h, value_h = current.as_h?, value.as_h?
      if current_h && value_h
        merged = current_h.dup
        value_h.each do |key, sub|
          merged[key] = merged.has_key?(key) ? combine(merged[key], sub) : sub
        end
        return JSON::Any.new(merged)
      end
      current_a, value_a = current.as_a?, value.as_a?
      return JSON::Any.new(current_a + value_a) if current_a && value_a
      value
    end
  end
end
