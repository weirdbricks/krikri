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
  #
  # Its `override` option (issue #2799) decides what happens to a key two
  # values define: the default `error` fails the merge, `warn` prints
  # ansible's "[WARNING]: The key ..." line, `ignore` says nothing, and both
  # non-error modes keep the later value. A key is only an override when the
  # two values are of unrelated types or when both are scalars whose values
  # differ - a dict replaced by a merged dict, or a list appended to, is the
  # merge itself.
  module MergeVariablesLookup
    class Error < Exception
      # Set when ansible-core's config manager rejected the option value: the
      # message is its first sentence and this tail is what real renders as
      # its own innermost cause stanza ("Valid values are: ...").
      property help_text : String?
    end

    # The plugin declares `override` with choices, so ansible-core's config
    # manager rejects any other value before the lookup body runs; a role's
    # `override=keep` is a hard failure, never a silently ignored setting.
    OVERRIDE_BEHAVIORS = ["error", "warn", "ignore"]

    def self.override_behavior(raw : String?) : String
      value = raw || "error"
      return value if OVERRIDE_BEHAVIORS.includes?(value)
      error = Error.new(
        "Invalid value '#{value}' for config 'override' for " \
        "'ansible_collections.community.general.plugins.lookup.merge_variables' lookup plugin.")
      error.help_text = "Valid values are: #{OVERRIDE_BEHAVIORS.join(", ")}"
      raise error
    end

    # krikri-jinja wraps a lookup failure in a TemplateError, so the render
    # chain only gets the message text back and cannot see help_text. Rebuild
    # the tail real prints as the failure's innermost stanza from the message;
    # real's innermost stanza is the option error alone, without the plugin
    # wrapper sentence.
    def self.config_cause_record(message : String) : String?
      detail = message.sub(/\AThe lookup plugin '[^']+' failed: /, "")
      label = "for config 'override' for " \
              "'ansible_collections.community.general.plugins.lookup.merge_variables' lookup plugin."
      return nil unless detail.includes?(label)
      "#{detail} Valid values are: #{OVERRIDE_BEHAVIORS.join(", ")}"
    end

    # *vars* is the whole variable scope, *patterns* the term list and
    # *initial* the already-rendered initial_value (nil when absent, as is a
    # JSON null: real's get_option returns None for both). The result is nil
    # when nothing matched and no initial value was given. *warning_sink*
    # receives the override=warn texts, which the engines print the way real's
    # Display does.
    def self.evaluate(vars : Hash(String, JSON::Any), patterns : Array(String),
                      pattern_type : String, initial : JSON::Any?,
                      override : String = "error",
                      warning_sink : Proc(String, Nil)? = nil) : JSON::Any?
      override = override_behavior(override)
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
          # Real builds this path once per variable and threads it through
          # the whole merge, appending keys without popping them, so a second
          # conflicting sibling reports the first one's key too
          # ("f_b.k.s"). The message must match, oddity included.
          result = merge(result, value, [name], override, warning_sink)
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
    # 'abc', 'True', 'None'). Nested values are str()'d as part of a container,
    # where Python quotes strings with repr().
    private def self.python_str(value : JSON::Any, nested : Bool = false) : String
      case raw = value.raw
      when Hash
        "{" + raw.map { |key, sub| "#{python_str(JSON::Any.new(key), nested: true)}: #{python_str(sub, nested: true)}" }.join(", ") + "}"
      when Array
        "[" + raw.map { |sub| python_str(sub, nested: true) }.join(", ") + "]"
      when String
        nested ? python_repr_string(raw) : raw
      when Nil  then "None"
      when Bool then raw ? "True" : "False"
      else           raw.to_s
      end
    end

    private def self.python_repr_string(text : String) : String
      if text.includes?('\'') && !text.includes?('"')
        "\"" + text.gsub('\\', "\\\\").gsub('"', "\\\"").gsub('\n', "\\n").gsub('\r', "\\r").gsub('\t', "\\t") + "\""
      else
        "'" + text.gsub('\\', "\\\\").gsub('\'', "\\'").gsub('\n', "\\n").gsub('\r', "\\r").gsub('\t', "\\t") + "'"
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

    # One merge step, mirroring the plugin's ObjectMerger defaults: dict+dict
    # deep-merges, list+list concatenates (list_merge=append), anything else
    # the later value replaces. Only the deep dict merge and the index merge
    # (which 12.5.0's list_merge=merge enables) report overrides; the default
    # append never does.
    private def self.merge(current : JSON::Any, value : JSON::Any, path : Array(String),
                           override : String, warning_sink : Proc(String, Nil)?) : JSON::Any
      current_h, value_h = current.as_h?, value.as_h?
      if current_h && value_h
        merged = current_h.dup
        value_h.each do |key, sub|
          if merged.has_key?(key)
            path << key
            combined = merge(merged[key], sub, path, override, warning_sink)
            before_override(path, merged[key], combined, override, warning_sink)
            merged[key] = combined
          else
            merged[key] = sub
          end
        end
        return JSON::Any.new(merged)
      end
      current_a, value_a = current.as_a?, value.as_a?
      return JSON::Any.new(current_a + value_a) if current_a && value_a
      value
    end

    # Real's before_override: a type conflict (neither value is an instance of
    # the other's type) or two different non-container values. Note the
    # old_value it is handed is the ORIGINAL left side, so replacing a dict
    # with its merged copy is not itself an override - the nested conflicts
    # that merge reported are.
    private def self.before_override(path : Array(String), old_value : JSON::Any, new_value : JSON::Any,
                                     override : String, warning_sink : Proc(String, Nil)?) : Nil
      conflict = type_conflict?(old_value, new_value) ||
                 (!container?(new_value) && !python_equal(old_value, new_value))
      return unless conflict
      message = "The key '#{path.last}' with value '#{python_str(old_value)}' " \
                "will be overwritten with value '#{python_str(new_value)}' from '#{path.join(".")}'"
      case override
      when "error" then raise Error.new(message)
      when "warn"  then warning_sink.try &.call(message)
      end
    end

    private def self.container?(value : JSON::Any) : Bool
      value.raw.is_a?(Hash) || value.raw.is_a?(Array)
    end

    private def self.type_conflict?(old_value : JSON::Any, new_value : JSON::Any) : Bool
      !python_isinstance?(old_value, python_type(new_value)) &&
        !python_isinstance?(new_value, python_type(old_value))
    end

    private def self.python_type(value : JSON::Any) : String
      case value.raw
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Hash    then "dict"
      when Array   then "list"
      else              "none"
      end
    end

    # Python's only cross-type isinstance relation among the values a lookup
    # can return: bool is a subclass of int.
    private def self.python_isinstance?(value : JSON::Any, type_name : String) : Bool
      own = python_type(value)
      own == type_name || (type_name == "int" && own == "bool")
    end

    # Python's `!=`, which compares numbers by value (1 == 1.0 == True) and
    # containers element-wise.
    private def self.python_equal(left : JSON::Any, right : JSON::Any) : Bool
      case python_type(left)
      when "dict" then python_hash_equal(left, right)
      when "list" then python_array_equal(left, right)
      when "none" then right.raw.nil?
      when "str"  then right.raw.is_a?(String) && left.as_s == right.as_s
      when "bool", "int", "float"
        python_numeric_equal?(left, right)
      else
        left == right
      end
    end

    private def self.python_hash_equal(left : JSON::Any, right : JSON::Any) : Bool
      left_hash, right_hash = left.as_h, right.as_h?
      return false unless right_hash && left_hash.size == right_hash.size
      left_hash.all? { |key, sub| right_hash.has_key?(key) && python_equal(sub, right_hash[key]) }
    end

    private def self.python_array_equal(left : JSON::Any, right : JSON::Any) : Bool
      left_array, right_array = left.as_a, right.as_a?
      return false unless right_array && left_array.size == right_array.size
      left_array.each_with_index.all? { |sub, index| python_equal(sub, right_array[index]) }
    end

    private def self.python_numeric_equal?(left : JSON::Any, right : JSON::Any) : Bool
      case right.raw
      when Bool, Int64, Float64 then python_number(left) == python_number(right)
      else                           false
      end
    end

    private def self.python_number(value : JSON::Any) : Float64
      case raw = value.raw
      when Bool    then raw ? 1.0 : 0.0
      when Int64   then raw.to_f
      when Float64 then raw
      else              0.0
      end
    end
  end
end
