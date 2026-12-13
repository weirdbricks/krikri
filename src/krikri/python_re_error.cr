module Krikri
  # Python's `re.compile` wording for a pattern PCRE2 refused to compile.
  #
  # Several ansible-core modules compile a user-supplied pattern inside the
  # module and hand `str(re.error)` straight to fail_json (wait_for's
  # `search_regex` does: `msg="Invalid regular expression: %s" % e`), and
  # `is match`/`is search` tests surface the same text through their plugin
  # failure, so the wording is user-visible output that has to match byte
  # for byte. krikri compiles with PCRE2, whose messages and error offsets
  # differ from Python's `sre_parse`: for an unterminated character set and
  # an unclosed group PCRE2 reports the END of the pattern/parse instead of
  # the offending `[`/`(`, and it words the same defect differently
  # ("missing terminating ] for character class" vs "unterminated character
  # set"). The scanners below relocate those two offsets by walking the
  # pattern (escapes skipped, a `]` immediately after `[` a literal member -
  # `[]]` is a class containing `]` - class contents ignored for the paren
  # scan).
  #
  # Only the wordings this repo has actually seen are translated; `nil` means
  # "not recognised", and the caller decides what to do with the raw PCRE2
  # text rather than guess.
  module PythonReError
    # "<text> at position <n>", the whole of what `str(re.error)` returns.
    # *offset_shift* corrects an offset PCRE2 reported for a pattern the
    # caller WRAPPED before compiling (the conditional evaluator's anchored
    # `is match` compiles `\A(?:<pattern>)`, which moves every reported
    # offset by the 3 characters of prefix).
    def self.message(pattern : String, pcre_message : String, offset_shift : Int32 = 0) : String?
      text = pcre_message
      offset = 0
      if at = text.rindex(" at ")
        reported = text[(at + 4)..].to_i? || 0
        text = text[0...at]
        offset = reported + offset_shift
      end
      offset = 0 if offset < 0

      if text.includes?("missing terminating ]")
        "unterminated character set at position #{unterminated_char_set_index(pattern) || offset}"
      elsif text.includes?("missing closing parenthesis")
        "missing ), unterminated subpattern at position #{outermost_unclosed_paren_index(pattern) || offset}"
      elsif text.includes?("unmatched closing parenthesis")
        "unbalanced parenthesis at position #{offset}"
      elsif text.includes?("quantifier does not follow a repeatable item")
        "nothing to repeat at position #{offset}"
      end
    end

    # The offset of the `[` that opened a character class still open at the
    # end of *pattern* (Python reports the class's own start; PCRE2 reports
    # the end of the pattern).
    def self.unterminated_char_set_index(pattern : String) : Int32?
      in_class = false
      class_start = 0
      i = 0
      while i < pattern.size
        char = pattern[i]
        if char == '\\'
          i += 2
          next
        end
        if in_class
          in_class = false if char == ']' && i > class_start + 1
        elsif char == '['
          in_class = true
          class_start = i
        end
        i += 1
      end
      in_class ? class_start : nil
    end

    # The offset of the OUTERMOST `(` still open at the end of *pattern*
    # (Python reports that one; PCRE2 reports where it gave up).
    def self.outermost_unclosed_paren_index(pattern : String) : Int32?
      depth = 0
      outer_open : Int32? = nil
      in_class = false
      class_start = 0
      i = 0
      while i < pattern.size
        char = pattern[i]
        if char == '\\'
          i += 2
          next
        end
        if in_class
          in_class = false if char == ']' && i > class_start + 1
        elsif char == '['
          in_class = true
          class_start = i
        elsif char == '('
          depth += 1
          outer_open = i if depth == 1
        elsif char == ')'
          depth -= 1
          outer_open = nil if depth == 0
        end
        i += 1
      end
      depth > 0 ? outer_open : nil
    end
  end
end
