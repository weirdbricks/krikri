require "yaml"

module Krikri
  # One task/play tag as YAML loaded it. ansible-core 2.21.6's
  # Taggable._load_tags keeps the native scalar type of list items
  # (bool/int/float/date/datetime) and only splits+strips a SCALAR string
  # on commas; krikri used to stringify every tag, so `--tags true` matched
  # `tags: [true]`, `--tags 2` matched `tags: [2]`, and float/date tags
  # silently ran instead of failing post-validation (issue #3625).
  #
  # *origin* is the (file, line, column) of the YAML item the tag came
  # from; runtime keyword validation points its innermost error link there
  # (real's FieldAttribute validation uses the loaded item's Origin).
  struct Tag
    alias Value = String | Bool | Int64 | Float64 | Time

    getter value : Value
    getter origin : {String, Int32, Int32}?

    def initialize(@value : Value, @origin : {String, Int32, Int32}? = nil)
    end

    def string_value : String?
      value = @value
      value.is_a?(String) ? value : nil
    end

    # Tag equality ignores origin: reverse_dedup keeps the first occurrence's
    # origin and combining tag lists stays idempotent.
    def ==(other : Tag) : Bool
      @value == other.value
    end

    def ==(other : String) : Bool
      (value = string_value) ? value == other : false
    end

    def ==(other : Value) : Bool
      @value == other
    end

    def hash(hasher)
      @value.class.name.hash(hasher)
      @value.hash(hasher)
    end

    def inspect(io : IO) : Nil
      io << Krikri::TagValues.python_repr_scalar(@value)
    end

    def to_s(io : IO) : Nil
      io << Krikri::TagValues.display_text(self)
    end
  end
end

# Keep `Array(Tag) == Array(String)` working when the String array is the
# LEFT operand (minitest's assert_equal tests expected == actual), since
# String#== only accepts a String.
class String
  def ==(other : Krikri::Tag) : Bool
    other == self
  end
end

module Krikri
  module TagValues
    extend self

    def origin_at(source_file : String?, source_map : YamlSourceMap?, path : String?) : {String, Int32, Int32}?
      return nil unless source_file && source_map && path
      pos = source_map.at?(path) || return nil
      {File.expand_path(source_file), pos[0], pos[1]}
    end

    # Real's Taggable._load_tags keeps float/date/datetime items in the list;
    # Task.post_validate later refuses anything not a str or int (bool is an
    # int subclass in Python, so it is accepted). This returns the type name
    # real's message spells, or nil when the item is valid.
    def invalid_type_name(tag : Tag) : String?
      case value = tag.value
      when String, Bool, Int64
        nil
      when Float64
        "float"
      when Time
        time_date_only?(value) ? "date" : "datetime"
      end
    end

    def time_date_only?(time : Time) : Bool
      time.offset == 0 && time.hour == 0 && time.minute == 0 &&
        time.second == 0 && time.nanosecond == 0
    end

    def string_tag?(tags : Array(Tag), name : String) : Bool
      tags.any? { |tag| (value = tag.string_value) ? value == name : false }
    end

    def intersect_strings?(tags : Array(Tag), names : Array(String)) : Bool
      names.any? { |name| string_tag?(tags, name) }
    end

    # Python repr() of one loaded tag value, for error-chain dumps.
    def python_repr_scalar(value : Tag::Value) : String
      case value
      when String  then RoleBoolKeywords.python_repr_string(value)
      when Bool    then value ? "True" : "False"
      when Int64   then value.to_s
      when Float64 then Krikri::PyDump.py_float_str(value)
      when Time    then python_time_repr(value)
      else              value.to_s
      end
    end

    def python_repr(tags : Array(Tag)) : String
      "[" + tags.map { |tag| python_repr_scalar(tag.value) }.join(", ") + "]"
    end

    private def python_time_repr(time : Time) : String
      if time_date_only?(time)
        return "datetime.date(#{time.year}, #{time.month}, #{time.day})"
      end

      micros = time.nanosecond // 1_000
      seconds = time.second
      fields = [time.year.to_s, time.month.to_s, time.day.to_s,
                time.hour.to_s, time.minute.to_s]
      if seconds != 0 || micros != 0
        fields << seconds.to_s
        fields << micros.to_s if micros != 0
      end
      text = "datetime.datetime(#{fields.join(", ")}"
      if (offset = time.offset) != 0
        text += ", tzinfo=datetime.timezone(datetime.timedelta(seconds=#{offset}))"
      end
      text + ")"
    end

    # Clean display for --list-tasks/--list-tags. Real crashes with a Python
    # TypeError joining/sorting non-string tags; krikri intentionally shows
    # them instead (see KNOWN_MISSING.md, #3625).
    def display_text(tag : Tag) : String
      case value = tag.value
      when String  then value
      when Bool    then value ? "true" : "false"
      when Int64   then value.to_s
      when Float64 then Krikri.python_float_text(value)
      when Time    then Krikri.python_yaml_time_text(value)
      else              value.to_s
      end
    end

    def sorted(tags : Array(Tag)) : Array(Tag)
      tags.sort do |left, right|
        lrank = rank(left.value)
        rrank = rank(right.value)
        if lrank != rrank
          lrank <=> rrank
        else
          compare_same(left.value, right.value)
        end
      end
    end

    private def rank(value : Tag::Value) : Int32
      case value
      when String  then 0
      when Bool    then 1
      when Int64   then 2
      when Float64 then 3
      when Time    then 4
      else              5
      end
    end

    # ameba:disable Metrics/CyclomaticComplexity
    private def compare_same(left : Tag::Value, right : Tag::Value) : Int32
      case left
      when String
        right.is_a?(String) ? ((left <=> right).try(&.sign) || 0) : 0
      when Bool
        right.is_a?(Bool) ? (left ? 1 : 0) - (right ? 1 : 0) : 0
      when Int64
        right.is_a?(Int64) ? ((left <=> right).try(&.sign) || 0) : 0
      when Float64
        right.is_a?(Float64) ? ((left <=> right).try(&.sign) || 0) : 0
      when Time
        right.is_a?(Time) ? ((left <=> right).try(&.sign) || 0) : 0
      else
        0
      end
    end
  end
end
