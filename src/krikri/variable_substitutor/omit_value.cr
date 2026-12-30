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
    # wording differs for `+` concatenation with a sequence on the left.
    def binary_op(op : String, other : KrikriJinja::AnyValue, reflected : Bool) : KrikriJinja::AnyValue?
      other_type = KrikriJinja.type_label(other)
      left_type = reflected ? other_type : python_type_name
      right_type = reflected ? python_type_name : other_type
      message = if op == "+" && reflected && other_type.in?("str", "list", "tuple")
                  %(can only concatenate #{other_type} (not "_OmitType") to #{other_type})
                else
                  "unsupported operand type(s) for #{op}: '#{left_type}' and '#{right_type}'"
                end
      raise KrikriJinja::TemplateError.new(message, 0,
        kind: KrikriJinja::ErrorKind::Type, operand_types: [left_type, right_type])
    end

    def to_json_any : JSON::Any
      JSON::Any.new(Krikri::OMIT_SENTINEL)
    end
  end
end
