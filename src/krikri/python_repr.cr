module Krikri
  # Python's repr() of a `str`, for every ansible message that formats a
  # value with `!r`/`%r`: a loop-item label, the `register:` refusal's
  # "Invalid variable name ..." text, and the role-not-found message's
  # role name (role/definition.py raises
  # `f"The role {role_name!r} was not found in: ..."`). Python quotes with
  # ' unless the string holds ' and no ", doubles every backslash, and
  # escapes control bytes as \n/\r/\t or lowercase \xNN (issue #1218,
  # #2837). Non-printable non-ASCII (private-use / noncharacter code points)
  # uses lowercase \uXXXX / \UXXXXXXXX like CPython's repr.
  module PythonRepr
    extend self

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
