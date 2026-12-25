require "json"
require "yaml"
require "./role_bool_keywords"

module Krikri
  # The `port:` keyword ansible-core accepts at play, block and task scope.
  # It is NOT a template variable (a block `port: 2222` leaves
  # `ansible_port` undefined - live-verified vs 2.21.6): real declares
  # `port` as a Base FieldAttribute (isa='int', ansible/playbook/base.py)
  # that the Block/Task inheritance chain resolves nearest-wins, and the
  # ssh connection plugin then consumes as its own `port` option - only
  # when no ansible_port/ansible_ssh_port VARIABLE supplies one, since a
  # plugin's `vars:` list outranks its `keyword:` list
  # (ansible/config/manager.py#get_config_value_and_origin). The int
  # conversion is Base._get_validated_value's: an existing int (bool
  # included) passes through, anything else goes through Python's
  # Decimal() and is refused when it would truncate, with the value's
  # Python repr in the message.
  #
  # Lives in its own file because the parser records the raw value and
  # the task executor both renders it and raises real's conversion
  # failure - neither can require the other.
  module PortKeyword
    # One `port:` value as written: a literal int, a raw Jinja expression
    # (rendered and converted at task post-validation time), or the raw
    # text whose literal conversion failed. `written` is false for an
    # absent key AND for an explicit null, which ansible treats as unset
    # so the enclosing block/play value inherits (a child task does not
    # shadow its block with `port: ~`).
    struct Value
      getter number : Int32?
      getter expr : String?
      getter invalid : String?

      def initialize(@number : Int32?, @expr : String?, @invalid : String?, @written : Bool)
      end

      def self.unset : Value
        new(nil, nil, nil, false)
      end

      def written? : Bool
        @written
      end
    end

    # A whole-template expression (`{{ ... }}`) is evaluated for its
    # TYPED value so a rendered number prints unquoted in the conversion
    # error, exactly like real (`port: "{{ 22.5 }}"` -> `The value 22.5`,
    # `port: "{{ 'abc' }}"` -> `The value 'abc'`).
    WHOLE_EXPRESSION = /\A\{\{\s*((?:(?!\}\}).)*)\s*\}\}\z/m

    def self.parse(yaml : YAML::Any?) : Value
      return Value.unset if yaml.nil?
      return Value.unset if yaml.raw.nil?
      if raw = yaml.raw.as?(String)
        if raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
          return Value.new(nil, raw, nil, true)
        end
      end
      number, invalid = literal(yaml)
      Value.new(number, nil, invalid, true)
    end

    # Ansible's int field conversion over a literal YAML scalar.
    def self.literal(yaml : YAML::Any) : {Int32?, String?}
      case raw = yaml.raw
      when Bool
        {raw ? 1 : 0, nil}
      when Int64
        {int_port(raw), nil}
      when Float64
        float_port(raw)
      when String
        from_string(raw)
      else
        {nil, RoleBoolKeywords.python_repr(yaml)}
      end
    end

    # The same conversion over an already-rendered template result. A
    # JSON string is converted like a YAML string (quoted repr when it
    # fails); a JSON number prints unquoted.
    def self.from_json(value : JSON::Any?) : {Int32?, String?}
      return {nil, nil} if value.nil?
      case raw = value.raw
      when Nil
        {nil, nil}
      when Bool
        {raw ? 1 : 0, nil}
      when Int64
        {int_port(raw), nil}
      when Float64
        float_port(raw)
      when String
        from_string(raw)
      else
        {nil, json_repr(value)}
      end
    end

    private def self.int_port(value : Int64) : Int32?
      value.in?(Int32::MIN..Int32::MAX) ? value.to_i32 : nil
    end

    # Decimal(22.0) == 22 is accepted; any fraction is refused.
    private def self.float_port(value : Float64) : {Int32?, String?}
      if value.finite? && value == value.trunc && value.in?(Int32::MIN..Int32::MAX)
        {value.to_i32, nil}
      else
        {nil, python_float_repr(value)}
      end
    end

    # Base._get_validated_value's Decimal() path over a string: like
    # Python's int(Decimal(s)), an integral decimal representation (a
    # fraction of zero, an exponent, surrounding whitespace, a sign) is
    # accepted, anything else is refused and echoes the string in repr.
    def self.from_string(raw : String) : {Int32?, String?}
      text = raw.strip
      unless text.matches?(/\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?\z/)
        return {nil, RoleBoolKeywords.python_repr_string(raw)}
      end
      number = text.to_f64?
      return {nil, RoleBoolKeywords.python_repr_string(raw)} unless number && number.finite?
      return {nil, RoleBoolKeywords.python_repr_string(raw)} unless number == number.trunc
      {number.in?(Int32::MIN..Int32::MAX) ? number.to_i32 : nil, nil}
    end

    # Python's repr() for a float, used in the conversion message. Crystal
    # prints 22.5 the same; the trailing ".0" on an integral float never
    # reaches here (it converts successfully).
    private def self.python_float_repr(value : Float64) : String
      text = value.to_s
      text.includes?('.') || text.includes?('e') || text.includes?('E') ? text : "#{text}.0"
    end

    private def self.json_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil    then "None"
      when Bool   then raw ? "True" : "False"
      when String then RoleBoolKeywords.python_repr_string(raw)
      when Array  then "[" + raw.map { |item| json_repr(item) }.join(", ") + "]"
      when Hash   then "{" + raw.map { |key, item| "#{RoleBoolKeywords.python_repr_string(key.to_s)}: #{json_repr(item)}" }.join(", ") + "}"
      else             raw.to_s
      end
    end
  end
end
