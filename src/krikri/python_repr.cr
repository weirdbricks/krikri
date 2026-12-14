module Krikri
  # Python's repr() of a `str`, for every ansible message that formats a
  # value with `!r`/`%r`: a loop-item label, the `register:` refusal's
  # "Invalid variable name ..." text, and the role-not-found message's
  # role name (role/definition.py raises
  # `f"The role {role_name!r} was not found in: ..."`). Python quotes with
  # ' unless the string holds ' and no ", doubles every backslash, and
  # escapes control bytes as \n/\r/\t or lowercase \xNN (issue #1218,
  # #2837). Non-printable non-ASCII is left as-is, a gap that predates the
  # cases these messages carry in practice.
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
            if char.ord < 0x20 || char.ord == 0x7f
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end
  end
end
