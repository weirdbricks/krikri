require "json"
require "yaml"
require "krikri-jinja/krikri_jinja"
require "./param_sentinels"

module Krikri
  # The canonical Python value formatting helpers used by every krikri
  # message/display/filter path: str() and repr() of JSON::Any/YAML::Any
  # values, plus the scalar primitives delegated to krikri-jinja (whose
  # engine renders the same Python semantics for AnyValue). Bigint sentinel
  # strings and key markers keep their bare Python scalar spellings, a
  # temporal wire value stringifies to its Python text form (see
  # Krikri.temporal_wire_info), and string repr matches CPython including
  # control and private-use/noncharacter escapes (issue #3622).
  module PythonRepr
    extend self

    # Python's repr() of a str, for every ansible message that formats a
    # value with `!r`/`%r`: a loop-item label, the `register:` refusal's
    # "Invalid variable name ..." text, and the role-not-found message's
    # role name (role/definition.py raises
    # `f"The role {role_name!r} was not found in: ..."`). Python quotes with
    # ' unless the string holds ' and no ", doubles every backslash, and
    # escapes control bytes as \n/\r/\t or lowercase \xNN (issue #1218,
    # #2837). Non-printable non-ASCII (private-use / noncharacter code points)
    # uses lowercase \uXXXX / \UXXXXXXXX like CPython's repr.
    def string(raw : String) : String
      quote = raw.includes?("'") && !raw.includes?("\"") ? "\"" : "'"
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'     then io << "\\\\"
          when '\n'     then io << "\\n"
          when '\r'     then io << "\\r"
          when '\t'     then io << "\\t"
          when quote[0] then io << '\\' << char
          else
            escape_nonprintable(io, char)
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    # Python's str()/repr() of a float (non-finite values lowercase
    # inf/-inf/nan; finite values use Python's repr spelling). Delegates to
    # the engine's canonical formatter.
    def float(raw : Float64) : String
      KrikriJinja.py_float_str(raw)
    end

    # Python's repr() of a JSON value: True/False/None, single-quoted
    # strings/dict keys, insertion-order dicts and lists; a marked bigint
    # string and marked dict keys print bare like Python ints/bools/None.
    # A user string carrying escaped marker-namespace characters is restored
    # before repr, like #3622's ResultDisplay formatting did.
    def repr(value : JSON::Any) : String
      case raw = value.raw
      when Hash(String, JSON::Any)
        inner = raw.map { |k, v| "#{Krikri.key_marker_repr(k) || Krikri.bigint_digits(k) || string(k)}: #{repr(v)}" }.join(", ")
        "{#{inner}}"
      when Array(JSON::Any)
        "[" + raw.map { |v| repr(v) }.join(", ") + "]"
      when Nil          then "None"
      when Bool         then raw ? "True" : "False"
      when Float64      then float(raw)
      when Int64, Int32 then raw.to_s
      when String
        Krikri.bigint_digits(raw) || string(Krikri.unescape_user_markers(raw))
      else
        string(raw.as(String))
      end
    end

    # Python's str() of a JSON value: a bare string is unquoted (temporal
    # wire strings render their Python text form; bigint sentinel strings
    # bare digits), every container renders as repr().
    def str(value : JSON::Any) : String
      case raw = value.raw
      when Nil then "None"
      when String
        if info = Krikri.temporal_wire_info(raw)
          info[:text]
        else
          Krikri.bigint_digits(raw) || raw
        end
      when Bool         then raw ? "True" : "False"
      when Int64, Int32 then raw.to_s
      when Float64      then float(raw)
      when Array, Hash  then repr(value)
      else                   raw.to_s
      end
    end

    # Python's repr() of a YAML scalar/container (include_role keyword
    # errors format YAML values with repr()).
    def repr(value : YAML::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then float(raw)
      when String  then string(raw)
      when Array(YAML::Any)
        "[" + raw.map { |item| repr(item) }.join(", ") + "]"
      when Hash(YAML::Any, YAML::Any)
        "{" + raw.map { |key, item| "#{string(key.to_s)}: #{repr(item)}" }.join(", ") + "}"
      else raw.to_s
      end
    end

    private def escape_nonprintable(io : IO, char : Char) : Nil
      code = char.ord
      if code < 0x20 || code == 0x7f || (0x80 <= code <= 0x9f)
        io << "\\x" << code.to_s(16).rjust(2, '0')
      elsif private_or_noncharacter?(code)
        if code <= 0xFFFF
          io << "\\u" << code.to_s(16).rjust(4, '0')
        else
          io << "\\U" << code.to_s(16).rjust(8, '0')
        end
      else
        io << char
      end
    end

    private def private_or_noncharacter?(code : Int32) : Bool
      (0xE000 <= code <= 0xF8FF) || (0xF0000 <= code <= 0xFFFFD) ||
        (0x100000 <= code <= 0x10FFFD) || (0xFDD0 <= code <= 0xFDEF) ||
        code == 0xFFFE || code == 0xFFFF
    end
  end
end
