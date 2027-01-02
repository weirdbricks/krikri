require "krikri-jinja/krikri_jinja"
require "../param_sentinels"
require "./jinja_renderer"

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
      # Ansible's operand TypeError names the runtime class, so a Markup or
      # a datatagged/lazy container keeps its own name rather than collapsing
      # to str/int/dict (markupsafe's Markup arithmetic returns NotImplemented,
      # which also keeps CPython on the generic wording).
      other_type = VariableSubstitutor::JinjaRenderer.runtime_type_name(other)
      left_type = reflected ? other_type : python_type_name
      right_type = reflected ? python_type_name : other_type
      family = sequence_family(other)
      message = binary_op_message(op, family, other_type, left_type, right_type, reflected)
      raise KrikriJinja::TemplateError.new(message, 0,
        kind: KrikriJinja::ErrorKind::Type, operand_types: [left_type, right_type])
    end

    # The Python base class whose blocked binary operation raises the
    # sequence-specific wording. Markup subclasses str but overrides the
    # arithmetic dunders, so it is not in this family.
    private def sequence_family(other : KrikriJinja::AnyValue) : String?
      case other.raw
      when String                  then "str"
      when Array                   then "list"
      when KrikriJinja::TupleValue then "tuple"
      when KrikriJinja::BytesValue then "bytes"
      end
    end

    private def binary_op_message(op : String, family : String?, other_type : String,
                                  left_type : String, right_type : String, reflected : Bool) : String
      if op == "+" && reflected && family.in?("str", "list", "tuple")
        %(can only concatenate #{family} (not "#{python_type_name}") to #{family})
      elsif op == "+" && reflected && family == "bytes"
        # CPython's bytes.__add__ names the rejected type unquoted.
        "can't concat #{python_type_name} to bytes"
      elsif op == "*" && family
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
