require "krikri-jinja/krikri_jinja"
require "../param_sentinels"

module Krikri
  # Ansible's `_OmitType` singleton behind the `omit` global: an opaque,
  # truthy object whose str/repr is "<<Omit>>" and which rejects binary
  # arithmetic (`'a' + omit` raises TypeError; `'a' ~ omit` renders
  # "a<<Omit>>"). Crossing back into krikri's JSON world yields
  # OMIT_SENTINEL so whole-value params still drop and containers still
  # elide their members.
  class OmitValue < KrikriJinja::HostObject
    INSTANCE = new

    def to_s(io : IO) : Nil
      io << "<<Omit>>"
    end

    def repr : String
      "<<Omit>>"
    end

    def python_type_name : String
      "_OmitType"
    end

    def compare(other : KrikriJinja::AnyValue) : Int32?
      other.raw.is_a?(OmitValue) ? 0 : nil
    end

    # Python has no arithmetic methods on `_OmitType`; the exact TypeError
    # wording differs for sequence concatenation/repetition and `**`.
    def binary_op(op : String, other : KrikriJinja::AnyValue, reflected : Bool) : KrikriJinja::AnyValue?
      other_type = KrikriJinja.type_label(other)
      left_type = reflected ? other_type : python_type_name
      right_type = reflected ? python_type_name : other_type
      message = binary_op_message(op, other_type, left_type, right_type, reflected)
      raise KrikriJinja::TemplateError.new(message, 0,
        kind: KrikriJinja::ErrorKind::Type, operand_types: [left_type, right_type])
    end

    private def binary_op_message(op : String, other_type : String, left_type : String,
                                  right_type : String, reflected : Bool) : String
      if op == "+" && reflected && other_type.in?("str", "list", "tuple")
        %(can only concatenate #{other_type} (not "#{python_type_name}") to #{other_type})
      elsif op == "+" && reflected && other_type == "bytes"
        # CPython's bytes.__add__ names the rejected type unquoted.
        "can't concat #{python_type_name} to bytes"
      elsif op == "*" && other_type.in?("str", "list", "tuple", "bytes")
        # A sequence operand repeats through its own __mul__/__rmul__, which
        # blames the non-int operand (this object) rather than naming both.
        "can't multiply sequence by non-int of type '#{python_type_name}'"
      elsif op == "**"
        "unsupported operand type(s) for ** or pow(): '#{left_type}' and '#{right_type}'"
      else
        "unsupported operand type(s) for #{op}: '#{left_type}' and '#{right_type}'"
      end
    end

    def to_json_any : JSON::Any
      JSON::Any.new(Krikri::OMIT_SENTINEL)
    end
  end
end
