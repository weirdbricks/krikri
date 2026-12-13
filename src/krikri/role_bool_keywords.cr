require "json"
require "yaml"

module Krikri
  # include_role:/import_role:'s own boolean keywords (`public:`,
  # `allow_duplicates:`, `rolespec_validate:`, `rescuable:`) are converted to a Python
  # bool by ansible-core 2.19.11 BEFORE the role itself is
  # resolved, and a value that is not a bool at all fails the task with a
  # three-link cause chain:
  #
  #     [ERROR]: Task failed: Error processing keyword 'public':
  #     The value 'snhvdg' could not be converted to 'bool'.
  #
  #     Task failed.
  #     Origin: pb.yml:4:5
  #     ...
  #     <<< caused by >>>
  #     Error processing keyword 'public'.
  #     Origin: pb.yml:5:81
  #     ...
  #     <<< caused by >>>
  #     The value 'snhvdg' could not be converted to 'bool'.
  #     Origin: pb.yml:5:81
  #
  # The same conversion failure on a STATIC import_role: aborts the whole
  # run at playbook-load time instead (rc=4, no play banner, and the
  # chain without its "Task failed." link) - same split Ansible has between
  # IncludeRole.load and the dynamic task body. What is convertible is
  # ansible's own BOOLEANS set (case-insensitive y/yes/on/1/true/t and
  # n/no/off/0/false/f), plus 0/1 and 0.0/1.0 as numbers, plus None;
  # every other number, list and mapping is refused (live-verified vs
  # 2.19.11: `public: 2` fails, `public: 1` does not).
  #
  # Lives in its own file because both the parser (which needs it at
  # parse time, for import_role:) and the task executor (which needs it
  # at run time, for include_role:) use it, and neither can require the
  # other's file without a cycle.
  module RoleBoolKeywords
    # Ansible's own conversion order - public is converted before
    # allow_duplicates, which is converted before rolespec_validate, which
    # is converted before rescuable
    # (live-verified vs 2.19.11 for the first three, vs 2.21.6 for
    # rescuable: a task with both rolespec_validate and rescuable
    # unconvertible reports `rolespec_validate`).
    KEYWORDS = %w[public allow_duplicates rolespec_validate rescuable]

    TRUE_WORDS  = %w[y yes on 1 true t]
    FALSE_WORDS = %w[n no off 0 false f]

    # One unconvertible keyword, as Ansible's error block needs it: the
    # keyword's own name, the value in Python repr() form (the innermost
    # chain link quotes a string value, prints an int bare - Ansible's
    # message interpolates the value with repr(), live-verified), and
    # the value's source position when the parser could resolve one.
    struct Failure
      getter keyword : String
      getter value_repr : String
      property origin : Tuple(Int32, Int32)?

      def initialize(@keyword : String, @value_repr : String, @origin : Tuple(Int32, Int32)? = nil)
      end

      # Ansible's innermost cause link: "The value <repr> could not be
      # converted to 'bool'."
      def conversion_message : String
        "The value #{@value_repr} could not be converted to 'bool'."
      end

      # Ansible's middle cause link: "Error processing keyword '<kw>'."
      def keyword_message : String
        "Error processing keyword '#{@keyword}'."
      end

      # Ansible's collapsed brief - the whole chain joined with ": ", which
      # is what the "[ERROR]:" line shows and what a fatal dump carries.
      def brief : String
        "#{keyword_message.chomp('.')}: #{conversion_message}"
      end
    end

    # The first keyword (in Ansible's conversion order) whose value is not
    # convertible to a bool, or nil when they are all fine (or are
    # templated values, which real resolves before this conversion runs -
    # see the file comment).
    def self.failure(role_args : Hash(YAML::Any, YAML::Any)) : Failure?
      KEYWORDS.each do |keyword|
        value = role_args[keyword]?
        next unless value
        next if templated?(value)
        # One convertible keyword says nothing about the rest: real
        # converts every one of them in order and reports the first that
        # fails, so `public: true` followed by `rolespec_validate:
        # bluqcw` fails on rolespec_validate (live-verified vs 2.21.6).
        next if convertible_to_bool?(value)
        return Failure.new(keyword, python_repr(value))
      end
      nil
    end

    # A value Ansible would resolve before converting it; its conversion
    # (and any failure message) is the executor's own finalization path,
    # not this one.
    private def self.templated?(value : YAML::Any) : Bool
      value.as_s?.try { |text| text.includes?("{{") } || false
    end

    # The converted bool for a YAML value real's table accepts, or nil
    # when it refuses (the refusal itself is `failure` above). A null
    # converts to None - callers treat that as "unwritten".
    def self.convert(value : YAML::Any) : Bool?
      case raw = value.raw
      when Nil     then nil
      when Bool    then raw
      when Int64   then (raw == 0 || raw == 1) ? raw == 1 : nil
      when Float64 then (raw == 0.0 || raw == 1.0) ? raw == 1.0 : nil
      when String
        down = raw.downcase
        return true if TRUE_WORDS.includes?(down)
        return false if FALSE_WORDS.includes?(down)
        nil
      end
    end

    # The converted bool for a RENDERED value (a templated public:/
    # allow_duplicates: resolves per host before real converts it):
    # bools pass through, numbers 0/1 convert, strings go through the
    # same table - anything else is real's conversion failure.
    def self.convert_rendered(value : JSON::Any) : Bool?
      case raw = value.raw
      when Nil     then nil
      when Bool    then raw
      when Int64   then (raw == 0 || raw == 1) ? raw == 1 : nil
      when Float64 then (raw == 0.0 || raw == 1.0) ? raw == 1.0 : nil
      when String
        down = raw.downcase
        return true if TRUE_WORDS.includes?(down)
        return false if FALSE_WORDS.includes?(down)
        nil
      end
    end

    # Shared with PlayKeywords: ansible converts play keywords through
    # the same `boolean(strict=True)` tables.
    def self.convertible_to_bool?(value : YAML::Any) : Bool
      case raw = value.raw
      when Nil     then true
      when Bool    then true
      when Int64   then raw == 0 || raw == 1
      when Float64 then raw == 0.0 || raw == 1.0
      when String  then TRUE_WORDS.includes?(raw.downcase) || FALSE_WORDS.includes?(raw.downcase)
      else              false
      end
    end

    # Python repr() of a YAML value, as Ansible's error message renders it:
    # a string is quoted (with its quotes escaped), a container is
    # rendered with Python's spacing, scalars bare.
    def self.python_repr(value : YAML::Any) : String
      case raw = value.raw
      when Nil            then "None"
      when Bool           then raw ? "True" : "False"
      when Int64, Float64 then raw.to_s
      when String         then python_repr_string(raw)
      when Array(YAML::Any)
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash(YAML::Any, YAML::Any)
        "{" + raw.map { |key, item| "#{python_repr_string(key.to_s)}: #{python_repr(item)}" }.join(", ") + "}"
      else raw.to_s
      end
    end

    # Python escapes control characters in repr, so a raw newline in a
    # container member cannot leak into the one-line failure text.
    def self.python_repr_string(raw : String) : String
      ResultDisplay.python_repr_string(raw)
    end
  end
end
