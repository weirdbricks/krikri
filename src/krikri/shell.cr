# Single shared shell-quoting primitive. This used to exist as four
# independently-maintained copies (BasePlugin's instance method,
# PluginManager's, BatchScript's, and PluginHelpers::IptablesCommand's -
# the last of which had already drifted into a double-backslash escape
# that breaks on any embedded apostrophe), which is three chances too
# many for a security-relevant quoting function. Every shell-embedding
# call site goes through here.
module Krikri
  module Shell
    # Single-quotes *str* for shell embedding, escaping any embedded
    # single quote (POSIX `'\''` convention). Safe for arbitrary user
    # data - task param values included, not just our own base64
    # framing - since nothing inside single quotes is ever reinterpreted.
    def self.single_quote(str : String) : String
      "'" + str.gsub("'", "'\\''") + "'"
    end

    # Like single_quote, but leaves tokens Python's shlex.quote
    # considers safe (bare words, IPs/CIDRs, port lists) untouched, so
    # command strings built from well-formed input stay byte-identical
    # to their unquoted form. The safe set is shlex.quote's own: it
    # compiles its safe class `[\w@%+=:,./-]` with `re.ASCII`, and
    # Crystal's PCRE2 compiles `\w` with UCP - so the class is spelled
    # out ASCII here; with UCP `\w` a value like `é` was emitted bare
    # where shlex.quote reports `'é'` (#3729). Whitespace and the empty
    # string are NOT safe either: shlex.quote has no such exemption,
    # and the old "space/tab stay bare" behavior let a value word-split
    # into extra argv elements at call sites embedding it as one flag
    # value (firewalld's `--zone=`). Both predicates now answer every
    # input the way shlex.quote does, modulo single_quote's POSIX
    # `'\''` apostrophe spelling, which is shell-equivalent to shlex's
    # `'"'"'`.
    def self.quote_if_needed(str : String) : String
      quote_arg(str)
    end

    # One argv element, shlex.quote-quoted: a value that Ansible hands
    # to run_command as a single argv element (an executable, an image
    # reference, a path, a package name) must never word-split into
    # extra arguments. Well-formed tokens (the ASCII safe set above)
    # stay byte-identical; an empty value becomes `''` so it survives
    # as its own (empty) argument, exactly like shlex.quote.
    def self.quote_arg(str : String) : String
      return str if str.matches?(/\A[A-Za-z0-9_@%+=:,.\-\/]+\z/)
      single_quote(str)
    end

    # Python's shlex.split raises ValueError for malformed quoting, which
    # Ansible actions/modules surface as "No closing quotation" or "No
    # escaped character" instead of silently dropping the bad tail.
    class ShlexError < Exception
    end

    # Python `shlex.split` in posix mode, the way Ansible modules
    # turn a multi-argument string param (e.g. podman_image's
    # pull_extra_args) into argv elements: whitespace-separated tokens,
    # single-quoted runs literal, double-quoted runs honoring backslash
    # escapes only for \\ and " (like POSIX shlex, which keeps a backslash
    # before $, ` and newline literal), backslash outside quotes escaping
    # the next character. Each returned token is one argv element, ready
    # to be shell-quoted individually for embedding in a command string.
    def self.shlex_split(s : String) : Array(String)
      tokens = [] of String
      chars = s.chars
      current = IO::Memory.new
      in_token = false
      i = 0

      while i < chars.size
        c = chars[i]
        if ascii_shlex_whitespace?(c)
          if in_token
            tokens << current.to_s
            current.clear
            in_token = false
          end
          i += 1
        elsif c == '\''
          in_token = true
          i = consume_single_quoted(chars, i, current)
        elsif c == '"'
          in_token = true
          i = consume_double_quoted(chars, i, current)
        elsif c == '\\'
          in_token = true
          i = consume_escape(chars, i, current)
        else
          in_token = true
          current << c
          i += 1
        end
      end

      tokens << current.to_s if in_token
      tokens
    end

    # Python shlex splits only on ASCII space, tab, CR and LF; Crystal's
    # Char#whitespace? also includes Unicode White_Space (NBSP, VT, FF), which
    # real Ansible leaves inside a token instead of splitting on.
    private def self.ascii_shlex_whitespace?(c : Char) : Bool
      c == ' ' || c == '\t' || c == '\r' || c == '\n'
    end

    private def self.consume_single_quoted(chars : Array(Char), start : Int, current : IO::Memory) : Int
      i = start + 1
      while i < chars.size
        if chars[i] == '\''
          return i + 1
        end
        current << chars[i]
        i += 1
      end
      raise ShlexError.new("No closing quotation")
    end

    private def self.consume_double_quoted(chars : Array(Char), start : Int, current : IO::Memory) : Int
      i = start + 1
      while i < chars.size
        if chars[i] == '"'
          return i + 1
        elsif chars[i] == '\\'
          raise ShlexError.new("No escaped character") if i + 1 >= chars.size
          if "\\\"".includes?(chars[i + 1])
            current << chars[i + 1]
          else
            current << chars[i]
            current << chars[i + 1]
          end
          i += 2
        else
          current << chars[i]
          i += 1
        end
      end
      raise ShlexError.new("No closing quotation")
    end

    private def self.consume_escape(chars : Array(Char), start : Int, current : IO::Memory) : Int
      raise ShlexError.new("No escaped character") if start + 1 >= chars.size
      current << chars[start + 1]
      start + 2
    end
  end
end
