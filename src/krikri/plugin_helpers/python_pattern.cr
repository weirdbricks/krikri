# PythonPattern - scans a user-supplied pattern with Python's re._parser
# semantics, shared by replace, lineinfile and the assemble action's
# regexp validation. Rejects what PCRE2 would compile but Python rejects,
# rewrites constructs Python accepts and PCRE2 does not (\uXXXX,
# \Uhhhhhhhh, \Z, \N{NAME}, (?u), top-level POSIX-looking classes), and
# carries the positions python_pcre_error needs to translate a PCRE2
# compile error into Python's re.error wording.
require "../unicode_names_data"
require "../python_identifier_data"
require "../python_repr"

module Krikri
  module PythonPattern
    OCTAL_DIGITS         = "01234567"
    INLINE_FLAGS         = "aiLmsux"
    UNSETTABLE_FLAGS     = "auL"
    HEX_DIGITS           = "0123456789abcdefABCDEF"
    MULTILINE_LINE_START = "(?:(?<=\\n)|\\A)"
    # CPython's re._parser raises OverflowError("the repetition number is
    # too large") for a {m}/{m,n}/{,n} bound >= this (_sre.MAXREPEAT); the
    # bound is checked before any PCRE2 compile, so the scan error carries
    # Python's wording instead of PCRE2's "number too big" (>65535).
    MAXREPEAT = 4_294_967_295_i64
    # CPython's re._compiler raises "looks too much behind" when a
    # look-behind's fixed width exceeds MAXCODE ((1 << _CODEBITS) - 1,
    # 32-bit codes here, so the same value as MAXREPEAT).
    MAXCODE = 4_294_967_295_i64

    # The scan result: the PCRE2-ready pattern, the first Python-re
    # error the scan can state exactly (nil when none), the innermost
    # unterminated '(' and the '[' of an unterminated character class in
    # original pattern coordinates, and the length-changing output
    # rewrites ({output char index, output length, source char index,
    # source length}) that map PCRE2 error positions back to source.
    # named_groups maps each `(?P<name>...)` capture to its ordinal, for
    # callers that parse a replacement template's `\g<name>` references.
    record Scan, translated : String, error : String?,
      unclosed_paren : Int32?, open_class_start : Int32?,
      rewrites : Array({Int32, Int32, Int32, Int32})?,
      named_groups : Hash(String, Int32) = Hash(String, Int32).new

    # OverflowError text Python raises for a {m,n} bound >= MAXREPEAT;
    # carried as the scan error so callers surface it unchanged.
    REPEAT_OVERFLOW_ERROR = "the repetition number is too large"

    # Mutable scan cursor: the tokenizer is a single left-to-right pass
    # whose branches all advance the same cursor and append to the same
    # builder, so the per-character handlers share one context object
    # instead of threading six values through every call.
    private class Context
      getter chars : Array(Char)
      getter size : Int32
      getter builder : String::Builder
      getter rewrites : Array({Int32, Int32, Int32, Int32})
      getter paren_stack : Array(Int32)
      property builder_chars : Int32
      property class_start : Int32
      property? in_class : Bool
      property error : String?
      property index : Int32
      # Whether a `^` outside a class has to be emitted as "start of line,
      # including the position right after a trailing newline". Only
      # callers compiling with Python's re.MULTILINE need it (replace's
      # regexp:) - see emit_multiline_line_start.
      property? multiline_anchors : Bool
      property group_count : Int32
      getter named_groups : Hash(String, Int32)
      property? at_start : Bool
      property? global_ascii : Bool
      property? global_unicode : Bool
      # Capture ordinal opened by each '(' (nil for non-captures), popped
      # on ')' to keep open_groups in sync.
      getter paren_captures : Array(Int32?)
      getter open_groups : Set(Int32)
      # Group count at the entry of each open look-behind assertion. Python
      # refuses a backreference to a group DEFINED inside the same
      # look-behind ("cannot refer to group defined in the same lookbehind
      # subpattern"), where PCRE2 happily compiles it and matches nothing.
      # A nested look-behind keeps the outermost floor: a group defined
      # anywhere inside it is still defined in the same subpattern.
      getter lookbehind_floors : Array(Int32)
      # Numbered conditions `(?(N)...)` as {canonical digits, name position}.
      # re checks them only once the whole pattern is read, because a group
      # may be defined after the condition that names it.
      getter condition_refs : Array({String, Int32})

      def initialize(pattern : String, multiline_anchors : Bool)
        @chars = pattern.chars
        @size = @chars.size
        @multiline_anchors = multiline_anchors
        @builder = String::Builder.new
        @builder_chars = 0
        @rewrites = [] of {Int32, Int32, Int32, Int32}
        @paren_stack = [] of Int32
        @class_start = 0
        @in_class = false
        @error = nil
        @index = 0
        @group_count = 0
        @named_groups = Hash(String, Int32).new
        @at_start = true
        @global_ascii = false
        @global_unicode = false
        @paren_captures = [] of Int32?
        @open_groups = Set(Int32).new
        @lookbehind_floors = [] of Int32
        @condition_refs = [] of {String, Int32}
      end

      def append(char : Char)
        builder << char
        self.builder_chars += 1
      end
    end

    def self.scan(pattern : String, multiline_anchors : Bool = false) : Scan
      ctx = Context.new(pattern, multiline_anchors)
      while ctx.index < ctx.size && ctx.error.nil?
        if ctx.in_class?
          scan_class_char(ctx)
        else
          scan_code_char(ctx)
        end
      end
      if error = ctx.error
        return Scan.new(pattern, error, nil, nil, nil)
      end
      if error = validate_class_ranges(ctx.chars)
        return Scan.new(pattern, error, nil, nil, nil)
      end
      if error = validate_lookbehinds(ctx.chars)
        return Scan.new(pattern, error, nil, nil, nil)
      end
      if error = conditional_reference_error(ctx)
        return Scan.new(pattern, error, nil, nil, nil)
      end
      rewrites = ctx.rewrites
      Scan.new(ctx.builder.to_s, nil, ctx.paren_stack.last?,
        ctx.in_class? ? ctx.class_start : nil, rewrites.empty? ? nil : rewrites,
        ctx.named_groups)
    end

    # One character inside an unterminated-so-far character class:
    # escapes check (and may rewrite) exactly as outside, ']' closes
    # the class, anything else copies raw.
    private def self.scan_class_char(ctx : Context)
      ctx.at_start = false
      chars = ctx.chars
      i = ctx.index
      case chars[i]
      when '\\'
        consumed, err, replacement = check_escape(ctx, chars, i, true)
        if err
          ctx.error = err
          return
        end
        emit_escape(ctx, consumed, replacement, i)
      when ']'
        ctx.in_class = false
        ctx.append(']')
        ctx.index += 1
      when '['
        # Python has no POSIX character classes inside a class: the inner
        # '[' is a literal member. Escape it so PCRE2 does not read the
        # following [:name:]/[.x.]/[=x=] as POSIX syntax.
        emit_escape(ctx, 1, "\\[", i)
      else
        ctx.append(chars[i])
        ctx.index += 1
      end
    end

    # One character outside any character class: escapes, class open,
    # group open/close, plain copy.
    private def self.scan_code_char(ctx : Context) # ameba:disable Metrics/CyclomaticComplexity
      chars = ctx.chars
      i = ctx.index
      case chars[i]
      when '\\'
        ctx.at_start = false
        consumed, err, replacement = check_escape(ctx, chars, i, false)
        if err
          ctx.error = err
          return
        end
        emit_escape(ctx, consumed, replacement, i)
      when '['
        ctx.at_start = false
        open_class(ctx)
      when '('
        scan_group(ctx)
      when ')'
        ctx.at_start = false
        if opened = ctx.paren_stack.pop?
          ctx.lookbehind_floors.pop? if lookbehind_open?(chars, opened)
        end
        if capture = ctx.paren_captures.pop?
          ctx.open_groups.delete(capture)
        end
        ctx.append(')')
        ctx.index += 1
      when '{'
        ctx.at_start = false
        if error = brace_repeat_error(chars, i)
          # An invalid class range BEFORE this quantifier is a parse error
          # Python reaches first; class-range validation normally runs after
          # the scan, so rescue that earlier error here.
          ctx.error = validate_class_ranges(chars[0...i]) || error
          return
        end
        ctx.append(chars[i])
        ctx.index += 1
      when '^'
        ctx.at_start = false
        if ctx.multiline_anchors?
          emit_multiline_line_start(ctx)
        else
          ctx.append(chars[i])
          ctx.index += 1
        end
      else
        ctx.at_start = false
        ctx.append(chars[i])
        ctx.index += 1
      end
    end

    # The parse error for the brace quantifier starting at chars[open], or
    # nil when it is not a well-formed {m}/{m,n}/{,n} form or its bounds are
    # valid. Mirrors re._parser: a leading comma means min 0, an absent hi
    # means MAXREPEAT and is never itself checked, each present bound is
    # checked >= MAXREPEAT first (OverflowError wording), then min > max
    # ("min repeat greater than max repeat", positioned at the first digit).
    # A '{' not forming a quantifier (no '}', non-digit junk) is a literal.
    private def self.brace_repeat_error(chars : Array(Char), open : Int32) : String? # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      lo_start = open + 1
      return nil if lo_start >= size
      j = lo_start
      while j < size && chars[j].ascii_number?
        j += 1
      end
      lo_digits = chars[lo_start...j]
      hi_digits : Array(Char)? = nil
      if j < size && chars[j] == ','
        j += 1
        hi_start = j
        while j < size && chars[j].ascii_number?
          j += 1
        end
        hi_digits = chars[hi_start...j]
      elsif !lo_digits.empty?
        hi_digits = lo_digits
      end
      return nil unless j < size && chars[j] == '}'
      return nil if lo_digits.empty? && hi_digits.nil?
      return nil if lo_digits.empty? && hi_digits && hi_digits.empty?

      lo_overflow = !lo_digits.empty? && repeat_bound_atleast?(lo_digits, MAXREPEAT)
      hi_overflow = hi_digits && !hi_digits.empty? && repeat_bound_atleast?(hi_digits, MAXREPEAT)
      return REPEAT_OVERFLOW_ERROR if lo_overflow || hi_overflow
      if !lo_digits.empty? && hi_digits && !hi_digits.empty? &&
         repeat_bound_greater?(lo_digits, hi_digits)
        return "min repeat greater than max repeat at position #{open + 1}"
      end
      nil
    end

    # Whether decimal digit run *lo* is numerically greater than *hi*,
    # without allocating Int64s that could overflow on long digit strings.
    private def self.repeat_bound_greater?(lo : Array(Char), hi : Array(Char)) : Bool
      lstart = 0
      while lstart < lo.size && lo[lstart] == '0'
        lstart += 1
      end
      hstart = 0
      while hstart < hi.size && hi[hstart] == '0'
        hstart += 1
      end
      llen = lo.size - lstart
      hlen = hi.size - hstart
      return llen > hlen if llen != hlen
      offset = 0
      while offset < llen
        left = lo[lstart + offset]
        right = hi[hstart + offset]
        return left > right if left != right
        offset += 1
      end
      false
    end

    # Whether the decimal digit run is >= limit, without allocating an
    # Int64 that could overflow on an arbitrarily long digit string.
    private def self.repeat_bound_atleast?(digits : Array(Char), limit : Int64) : Bool
      first = 0
      while first < digits.size && digits[first] == '0'
        first += 1
      end
      return false if first == digits.size
      limit_digits = limit.to_s
      significant = digits.size - first
      return true if significant > limit_digits.size
      return false if significant < limit_digits.size

      digits[first...digits.size].join >= limit_digits
    end

    # Parse a decimal digit run as Int64, saturating at 1<<62 - widths
    # only need to compare against MAXREPEAT/MAXCODE, never exact values
    # beyond them.
    private def self.repeat_bound_value(digits : Array(Char)) : Int64
      value = 0_i64
      digits.each do |digit|
        value = value * 10 + (digit - '0').to_i64
        return (1_i64 << 62) if value > (1_i64 << 62)
      end
      value
    end

    # Saturating width multiply: repeats near MAXREPEAT must not wrap
    # Int64 on absurd products (e.g. nested groups each repeating).
    private def self.saturating_width_mul(a : Int64, b : Int64) : Int64
      return 0_i64 if a.zero? || b.zero?
      return (1_i64 << 62) if a > (1_i64 << 62) / b

      a * b
    end

    # Python's re.MULTILINE `^` - the only anchor whose Python and PCRE2
    # meanings differ - as the PCRE2 construct that reproduces it.
    #
    # CPython's engine (SRE_AT_BEGINNING_LINE) matches at offset 0 OR
    # wherever the previous subject character is a newline, and a trailing
    # newline counts: `re.sub('^', '> ', 'a\nb\n', flags=re.M)` makes THREE
    # substitutions, the last one in the empty line after the final
    # newline. PCRE2 documents its multiline circumflex as matching "after
    # any internal newline" - a final newline is not internal - so it
    # finds two, and Crystal's Regex#scan/gsub inherit that count. The same
    # split shows up on `^x?$` / `^.*$` over a newline-terminated file
    # (Python one more empty match at the end, PCRE2 none).
    #
    # `(?:(?<=\n)|\A)` is exactly SRE's rule, is zero-width, and uses only
    # non-capturing groups, so group numbering (and `replace:`'s \1
    # references) is unaffected. `$` needs no such rewrite: PCRE2's
    # multiline `$` already matches both before every newline and at
    # end-of-subject, which is Python's SRE_AT_END_LINE (#2647).
    private def self.emit_multiline_line_start(ctx : Context)
      append_rewritten(ctx, MULTILINE_LINE_START, ctx.index, 1)
      ctx.index += 1
    end

    # Appends a replacement for source[source, source_len] and, when its
    # length changes, records the rewrite so PCRE2 error offsets stay
    # mappable back to source char positions.
    private def self.append_rewritten(ctx : Context, text : String, source : Int32, source_len : Int32)
      ctx.rewrites << {ctx.builder_chars, text.size, source, source_len} if text.size != source_len
      ctx.builder << text
      ctx.builder_chars += text.size
    end

    # Emits one escape (or its replacement) into the builder and advances
    # the cursor - the shared tail of the in-class and outside-class escape
    # branches.
    private def self.emit_escape(ctx : Context, consumed : Int32, replacement : String?, source : Int32)
      if rep = replacement
        append_rewritten(ctx, rep, source, consumed)
      else
        consumed.times { |offset| ctx.builder << ctx.chars[source + offset] }
        ctx.builder_chars += consumed
      end
      ctx.index += consumed
    end

    private def self.open_class(ctx : Context)
      chars = ctx.chars
      i = ctx.index
      # PCRE2 probes '[' + ':'/'.'/'=' + ... + 'terminator]' at the TOP
      # level and refuses the whole pattern as a POSIX class/collating/
      # equivalence reference ("POSIX named classes are supported only
      # within a class", e.g. `[::]:80;`), where Python just opens a
      # literal class - Python's tokenizer never looks for POSIX syntax
      # outside a class. Escaping the member char defuses the PCRE2
      # misread without changing the Python membership; the rewrite is
      # recorded so a later PCRE2 compile error still maps back to
      # source offsets.
      if lead = posix_misread_lead?(chars, i, ctx.size)
        ctx.in_class = true
        ctx.class_start = i
        emit_escape(ctx, 2, "[\\#{lead}", i)
        return
      end
      # ']' as the first class member (after an optional ^) is
      # literal, exactly as Python's tokenizer treats it
      ctx.in_class = true
      ctx.class_start = i
      j = i + 1
      j += 1 if chars[j]? == '^'
      j += 1 if chars[j]? == ']'
      while i < j
        ctx.append(chars[i])
        i += 1
      end
      ctx.index = i
    end

    # The lead char (':', '.' or '=') when PCRE2's top-level
    # POSIX-syntax probe (check_posix_syntax) fires for the class opening
    # at chars[open], nil when the '[' parses as a plain class in both
    # engines. The probe takes the char after '[' as its terminator, then
    # scans forward - honouring backslash escapes, stopping at the first
    # unescaped ']' - for 'terminator]'. E.g. '[:a[b]:]' and
    # '[:a]b:]' compile (the probe aborts at the bare ']'), '[:\]:]'
    # does not (the escape is skipped), '[.:]' and '[=:]' do (the probe
    # needs the terminator+']' pair, not just ']').
    private def self.posix_misread_lead?(chars : Array(Char), open : Int32, size : Int32) : Char?
      lead = chars[open + 1]?
      return nil unless lead == ':' || lead == '.' || lead == '='
      j = open + 2
      while j < size
        case chars[j]
        when '\\'
          j += 2
        when ']'
          return nil
        else
          return lead if chars[j] == lead && chars[j + 1]? == ']'
          j += 1
        end
      end
      nil
    end

    private def self.scan_group(ctx : Context) # ameba:disable Metrics/CyclomaticComplexity
      chars = ctx.chars
      i = ctx.index
      size = ctx.size
      if i + 1 < size && chars[i + 1] == '?'
        if i + 2 >= size
          ctx.error = "unexpected end of pattern at position #{size}"
          return
        end
        marker = chars[i + 2]
        if marker.in?('i', 'L', 'm', 's', 'x', 'a', 'u', '-')
          scan_inline_flags(ctx, i)
          return
        end
        if err = check_extension(chars, i, size)
          ctx.error = err
          return
        end
        if marker == '#'
          # A comment is zero-width and invisible to re's at-start check
          # for global inline flags: `(?#x)(?i)a` is valid.
          ctx.paren_stack << i
          ctx.paren_captures << nil
          scan_comment_group(ctx)
          return
        end
        if marker == '('
          ctx.at_start = false
          ctx.paren_stack << i
          ctx.paren_captures << nil
          scan_conditional(ctx, i)
          return
        end
        ctx.at_start = false
        ctx.paren_stack << i
        if marker == 'P' && i + 3 < size && chars[i + 3] == '<'
          parse_named_group(ctx, i)
          return if ctx.error
          ordinal = ctx.group_count
          ctx.paren_captures << ordinal
          ctx.open_groups << ordinal
        elsif marker == 'P' && i + 3 < size && chars[i + 3] == '='
          validate_named_backref(ctx, i)
          return if ctx.error
          ctx.paren_captures << nil
        else
          ctx.paren_captures << nil
          if lookbehind_open?(chars, i)
            # A nested assertion keeps the outermost floor: a group defined
            # anywhere inside that subpattern is still "in the same
            # lookbehind" to Python.
            ctx.lookbehind_floors << (ctx.lookbehind_floors.last? || ctx.group_count)
          end
        end
        ctx.append('(')
        ctx.index += 1
      else
        ctx.at_start = false
        ctx.paren_stack << i
        ctx.group_count += 1
        ctx.paren_captures << ctx.group_count
        ctx.open_groups << ctx.group_count
        ctx.append('(')
        ctx.index += 1
      end
    end

    # Python's (?flags) / (?flags:...) inline flag section, including the
    # a/u/L rules for a str pattern, global-flag placement, and the
    # translation away of `u` (Python str patterns are unicode by default,
    # while PCRE2 has no (?u) flag - a global (?u) is dropped, a scoped
    # (?u:...) becomes (?:...)).
    private def self.scan_inline_flags(ctx : Context, i : Int32) : Nil # ameba:disable Metrics/CyclomaticComplexity
      chars = ctx.chars
      size = ctx.size
      j = i + 2
      add = String::Builder.new
      del = String::Builder.new
      add_ascii = false
      add_unicode = false
      if j < size && chars[j] != '-'
        loop do
          if j >= size
            ctx.error = "missing -, : or ) at position #{size}"
            return
          end
          ch = chars[j]
          break if ch == ')' || ch == ':' || ch == '-'
          unless INLINE_FLAGS.includes?(ch)
            ctx.error = ch.ascii_letter? ? "unknown flag at position #{j}" : "missing -, : or ) at position #{j}"
            return
          end
          if ch == 'L'
            ctx.error = "bad inline flags: cannot use 'L' flag with a str pattern at position #{j + 1}"
            return
          end
          if ch == 'a'
            if add_unicode
              ctx.error = "bad inline flags: flags 'a', 'u' and 'L' are incompatible at position #{j + 1}"
              return
            end
            add_ascii = true
          elsif ch == 'u'
            if add_ascii
              ctx.error = "bad inline flags: flags 'a', 'u' and 'L' are incompatible at position #{j + 1}"
              return
            end
            add_unicode = true
          end
          add << ch
          j += 1
        end
      end

      term = j < size ? chars[j] : nil
      if term == ')'
        unless ctx.at_start?
          ctx.error = "global flags not at the start of the expression at position #{i}"
          return
        end
        if (add_ascii && ctx.global_unicode?) || (add_unicode && ctx.global_ascii?)
          ctx.error = "ASCII and UNICODE flags are incompatible"
          return
        end
        translated = add.to_s.delete('u')
        ctx.global_ascii = true if add_ascii
        ctx.global_unicode = true if add_unicode
        output = translated.empty? ? "" : "(?#{translated})"
        append_rewritten(ctx, output, i, j - i + 1)
        ctx.index = j + 1
        return
      end

      if term == '-'
        j += 1
        if j >= size
          ctx.error = "missing flag at position #{j}"
          return
        end
        unless INLINE_FLAGS.includes?(chars[j])
          ctx.error = chars[j].ascii_letter? ? "unknown flag at position #{j}" : "missing flag at position #{j}"
          return
        end
        loop do
          if j >= size
            ctx.error = "missing : at position #{j}"
            return
          end
          ch = chars[j]
          break if ch == ':'
          unless INLINE_FLAGS.includes?(ch)
            ctx.error = ch.ascii_letter? ? "unknown flag at position #{j}" : "missing : at position #{j}"
            return
          end
          if UNSETTABLE_FLAGS.includes?(ch)
            ctx.error = "bad inline flags: cannot turn off flags 'a', 'u' and 'L' at position #{j + 1}"
            return
          end
          del << ch
          j += 1
        end
      elsif term != ':'
        ctx.error = "missing -, : or ) at position #{j}"
        return
      end

      add_str = add.to_s
      del_str = del.to_s
      if add_str.each_char.any? { |char| del_str.includes?(char) }
        ctx.error = "bad inline flags: flag turned on and off at position #{j}"
        return
      end
      prefix = String.build do |io|
        io << "(?"
        io << add_str.delete('u')
        unless del_str.empty?
          io << '-'
          io << del_str
        end
        io << ':'
      end
      append_rewritten(ctx, prefix, i, j + 1 - i)
      ctx.paren_stack << i
      ctx.paren_captures << nil
      ctx.at_start = false
      ctx.index = j + 1
    end

    # A (?#...) comment: Python skips it to its own ')' - which also
    # balances the '(' this scanner pushed, without ever opening a group.
    # PCRE2 ends a comment at the first ')' even when Python's escaped one
    # does not, so the body is blanked in the PCRE2 text: a comment never
    # changes what a pattern matches, and blanking keeps every char index.
    private def self.scan_comment_group(ctx : Context)
      i = ctx.index
      close = comment_close(ctx.chars, i)
      unless close
        ctx.error = "missing ), unterminated comment at position #{ctx.paren_stack.last}"
        return
      end
      ctx.paren_stack.pop
      ctx.paren_captures.pop?
      ctx.append('(')
      ctx.append('?')
      ctx.append('#')
      (i + 3...close).each { ctx.append(' ') }
      ctx.append(')')
      ctx.index = close + 1
    end

    # Whether a `(?#` comment opens at chars[i].
    private def self.comment_open?(chars : Array(Char), i : Int32) : Bool
      chars[i]? == '(' && chars[i + 1]? == '?' && chars[i + 2]? == '#'
    end

    # Index of the ')' that closes the `(?#` comment at chars[open], nil when
    # it never closes. re's tokenizer reads a backslash together with the
    # next character, so an escaped ')' does not end a comment: `(?#\))x` is
    # a comment followed by `x`.
    private def self.comment_close(chars : Array(Char), open : Int32) : Int32?
      j = open + 3
      while j < chars.size
        case chars[j]
        when '\\' then j += 2
        when ')'  then return j
        else           j += 1
        end
      end
      nil
    end

    # `(?(name)yes|no)` and `(?(N)yes|no)`, checked as re's parser checks
    # them while it reads: a name must already be defined, a number must not
    # be 0, and inside a look-behind the group must be closed and defined
    # before the assertion. Positions follow re: a name error points at the
    # name, a look-behind error at the token end after ')'.
    private def self.scan_conditional(ctx : Context, i : Int32) : Nil
      chars = ctx.chars
      size = ctx.size
      name_start = i + 3
      close = name_start
      while close < size && chars[close] != ')'
        close += 1
      end
      if close >= size
        ctx.error = close == name_start ? "missing group name at position #{name_start}" : "missing ), unterminated name at position #{name_start}"
        return
      end
      name = chars[name_start...close].join
      stop = close + 1
      if name.empty?
        ctx.error = "missing group name at position #{name_start}"
        return
      end
      condition = name
      if identifier_name?(name)
        ordinal = ctx.named_groups[name]?
        unless ordinal
          ctx.error = "unknown group name '#{name}' at position #{name_start}"
          return
        end
        if error = lookbehind_reference_error(ctx, ordinal, stop)
          ctx.error = error
          return
        end
      else
        digits = decimal_digits(name)
        unless digits
          ctx.error = "bad character in group name '#{name}' at position #{name_start}"
          return
        end
        if digits == "0"
          ctx.error = "bad group number at position #{name_start}"
          return
        end
        if error = lookbehind_reference_error(ctx, digits.to_i?, stop)
          ctx.error = error
          return
        end
        ctx.condition_refs << {digits, name_start}
        condition = digits
      end
      emit_escape(ctx, stop - i, "(?(#{condition})", i)
    end

    # re's checklookbehindgroup for a reference inside a look-behind: the
    # group must be closed and defined before the assertion. nil outside a
    # look-behind, and for a group the look-behind does not define itself.
    private def self.lookbehind_reference_error(ctx : Context, ordinal : Int32?, at : Int32) : String?
      floor = ctx.lookbehind_floors.last?
      return nil unless floor
      unless ordinal && ordinal <= ctx.group_count && !ctx.open_groups.includes?(ordinal)
        return "cannot refer to an open group at position #{at}"
      end
      if ordinal > floor
        return "cannot refer to group defined in the same lookbehind subpattern at position #{at}"
      end
      nil
    end

    # re's end-of-parse check on numbered conditions (grouprefpos): the first
    # one whose group the whole pattern never defines.
    private def self.conditional_reference_error(ctx : Context) : String?
      ctx.condition_refs.each do |digits, position|
        number = digits.to_i?
        next if number && number <= ctx.group_count
        return "invalid group reference #{digits} at position #{position}"
      end
      nil
    end

    private def self.parse_named_group(ctx : Context, i : Int32) : Nil
      chars = ctx.chars
      size = ctx.size
      name_start = i + 4
      j = name_start
      while j < size && chars[j] != '>'
        j += 1
      end
      if j >= size
        ctx.error = j == name_start ? "missing group name at position #{name_start}" : "missing >, unterminated name at position #{name_start}"
        return
      end
      name = chars[name_start...j].join
      if name.empty?
        ctx.error = "missing group name at position #{name_start}"
        return
      end
      unless identifier_name?(name)
        ctx.error = "bad character in group name '#{name}' at position #{name_start}"
        return
      end
      ctx.group_count += 1
      ordinal = ctx.group_count
      if previous = ctx.named_groups[name]?
        ctx.error = "redefinition of group name '#{name}' as group #{ordinal}; was group #{previous} at position #{name_start}"
        return
      end
      ctx.named_groups[name] = ordinal
    end

    private def self.validate_named_backref(ctx : Context, i : Int32) : Nil
      chars = ctx.chars
      size = ctx.size
      name_start = i + 4
      j = name_start
      while j < size && chars[j] != ')'
        j += 1
      end
      if j >= size
        ctx.error = j == name_start ? "missing group name at position #{name_start}" : "missing ), unterminated name at position #{name_start}"
        return
      end
      name = chars[name_start...j].join
      if name.empty?
        ctx.error = "missing group name at position #{name_start}"
      elsif !identifier_name?(name)
        ctx.error = "bad character in group name '#{name}' at position #{name_start}"
      elsif ordinal = ctx.named_groups[name]?
        if ctx.open_groups.includes?(ordinal)
          ctx.error = "cannot refer to an open group at position #{name_start}"
        elsif (floor = ctx.lookbehind_floors.last?) && ordinal > floor
          ctx.error = "cannot refer to group defined in the same lookbehind subpattern at position #{j + 1}"
        end
      else
        ctx.error = "unknown group name '#{name}' at position #{name_start}"
      end
    end

    # str.isidentifier(): '_' or an XID_Start character first, then
    # XID_Continue characters (python_identifier_data.cr). Shared with
    # replace's replacement-template parser for its \g<name> check.
    def self.identifier_name?(name : String) : Bool
      return false if name.empty?
      name.each_char.with_index do |char, index|
        next if char == '_'
        table = index.zero? ? PythonIdentifierData::XID_START : PythonIdentifierData::XID_CONTINUE
        return false unless range_start(table, char.ord)
      end
      true
    end

    # The digits of a numbered condition, as re reads them: isdecimal() and
    # isascii(), so ASCII digits only. Returned canonically (no leading
    # zeros, "0" for zero); nil for anything else.
    private def self.decimal_digits(text : String) : String?
      return nil if text.empty? || !text.each_char.all?(&.ascii_number?)
      canonical = text.lstrip('0')
      canonical.empty? ? "0" : canonical
    end

    # The first codepoint of the range holding `codepoint` in a sorted,
    # disjoint table of inclusive ranges, nil when no range holds it.
    private def self.range_start(table : Array({Int32, Int32}), codepoint : Int32) : Int32?
      low = 0
      high = table.size - 1
      while low <= high
        mid = (low + high) // 2
        first, last = table[mid]
        if codepoint < first
          high = mid - 1
        elsif codepoint > last
          low = mid + 1
        else
          return first
        end
      end
      nil
    end

    # After '(': Python's extension dispatch, exactly as
    # re._parser._parse orders it.
    private def self.check_extension(chars : Array(Char), i : Int32, size : Int32) : String?
      if i + 2 >= size
        return "unexpected end of pattern at position #{size}"
      end
      case chars[i + 2]
      when 'P'
        if i + 3 >= size
          return "unexpected end of pattern at position #{size}"
        end
        following = chars[i + 3]
        unless following == '<' || following == '='
          return "unknown extension ?P#{following} at position #{i + 1}"
        end
      when '<'
        if i + 3 >= size
          return "unexpected end of pattern at position #{size}"
        end
        following = chars[i + 3]
        unless following == '=' || following == '!'
          return "unknown extension ?<#{following} at position #{i + 1}"
        end
      when ':', '#', '=', '!', '(', '>'
        nil
      else
        "unknown extension ?#{chars[i + 2]} at position #{i + 1}"
      end
    end

    # The escape at chars[i] == '\\'. Returns {source chars consumed,
    # error?, replacement?}.
    private def self.check_escape(ctx : Context, chars : Array(Char), i : Int32, in_class : Bool) : {Int32, String?, String?}
      if i + 1 >= chars.size
        return {1, "bad escape (end of pattern) at position #{i}", nil}
      end
      c = chars[i + 1]
      if c.ascii_number?
        return check_numeric_escape(ctx, chars, i, c, in_class)
      end
      return {2, nil, nil} unless c.ascii_letter?
      check_letter_escape(chars, i, c, in_class)
    end

    private def self.check_numeric_escape(ctx : Context, chars : Array(Char), i : Int32, c : Char, in_class : Bool) : {Int32, String?, String?} # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      if c == '0' || in_class
        unless OCTAL_DIGITS.includes?(c)
          return {2, "bad escape \\#{c} at position #{i}", nil}
        end
        digits = c.to_s
        j = i + 2
        while digits.size < 3 && j < size && OCTAL_DIGITS.includes?(chars[j])
          digits += chars[j].to_s
          j += 1
        end
        value = digits.to_i(8)
        if value > 0o377
          return {j - i, "octal escape value \\#{digits} outside of range 0-0o377 at position #{i}", nil}
        end
        return {j - i, nil, "\\x{#{value.to_s(16)}}"}
      end
      j = i + 2
      digits = c.to_s
      if j < size && chars[j].ascii_number?
        second = chars[j]
        if OCTAL_DIGITS.includes?(c) && OCTAL_DIGITS.includes?(second) && j + 1 < size && OCTAL_DIGITS.includes?(chars[j + 1])
          three = "#{c}#{second}#{chars[j + 1]}"
          value = three.to_i(8)
          if value > 0o377
            return {4, "octal escape value \\#{three} outside of range 0-0o377 at position #{i}", nil}
          end
          return {4, nil, "\\x{#{value.to_s(16)}}"}
        end
        digits += second.to_s
      end
      group = digits.to_i
      if group > ctx.group_count
        return {digits.size + 1, "invalid group reference #{group} at position #{i + 1}", nil}
      end
      if ctx.open_groups.includes?(group)
        return {digits.size + 1, "cannot refer to an open group at position #{i}", nil}
      end
      if (floor = ctx.lookbehind_floors.last?) && group > floor
        return {digits.size + 1,
                "cannot refer to group defined in the same lookbehind subpattern at position #{i + digits.size + 1}", nil}
      end
      {digits.size + 1, nil, nil}
    end

    private def self.check_letter_escape(chars : Array(Char), i : Int32, c : Char, in_class : Bool) : {Int32, String?, String?}
      case c
      when 'a', 'b', 'f', 'n', 'r', 't', 'v', 'd', 'D', 's', 'S', 'w', 'W'
        {2, nil, nil}
      when 'x'
        check_hex_escape(chars, i, 2, 'x')
      when 'u'
        check_hex_escape(chars, i, 4, 'u')
      when 'U'
        check_hex_escape(chars, i, 8, 'U')
      when 'N'
        check_name_escape(chars, i)
      when 'A', 'B'
        check_anchor_escape(i, c, in_class)
      when 'Z'
        in_class ? {2, "bad escape \\Z at position #{i}", nil} : {2, nil, "\\z"}
      else
        {2, "bad escape \\#{c} at position #{i}", nil}
      end
    end

    private def self.check_hex_escape(chars : Array(Char), i : Int32, width : Int32, letter : Char) : {Int32, String?, String?}
      hex = hex_run(chars, i + 2, width)
      if hex.size == width
        replacement = width == 2 ? nil : "\\x{#{hex}}"
        {width + 2, nil, replacement}
      else
        {2, "incomplete escape \\#{letter}#{hex} at position #{i}", nil}
      end
    end

    # \N{NAME} - Python's re resolves the name through unicodedata.lookup and
    # carries the codepoint as a literal; PCRE2 refuses the escape outright
    # ("PCRE2 does not support \F, \L, \l, \N{name}, \U, or \u"). Resolve it
    # here and rewrite to PCRE2's \x{...}, with re's own wording and position
    # for the three ways it fails. lookup() answers single codepoints only, so
    # a named sequence (KEYCAP NUMBER SIGN) is an undefined name for real too
    # (ord() raises there and re reports it as undefined).
    private def self.check_name_escape(chars : Array(Char), i : Int32) : {Int32, String?, String?}
      size = chars.size
      unless i + 2 < size && chars[i + 2] == '{'
        return {2, "missing { at position #{i + 2}", nil}
      end
      close = i + 3
      while close < size && chars[close] != '}'
        close += 1
      end
      if close >= size
        message = close == i + 3 ? "missing character name at position #{i + 3}" : "missing }, unterminated name at position #{i + 3}"
        return {size - i, message, nil}
      end
      name = chars[i + 3...close].join
      if name.empty?
        return {close - i + 1, "missing character name at position #{i + 3}", nil}
      end
      if codepoint = Krikri::UnicodeNames.lookup(name)
        return {close - i + 1, nil, "\\x{#{codepoint.to_s(16)}}"}
      end
      {close - i + 1, "undefined character name #{PythonRepr.string(name)} at position #{i}", nil}
    end

    private def self.check_anchor_escape(i : Int32, c : Char, in_class : Bool) : {Int32, String?, String?}
      if in_class
        {2, "bad escape \\#{c} at position #{i}", nil}
      else
        {2, nil, nil}
      end
    end

    private def self.hex_run(chars : Array(Char), from : Int32, limit : Int32) : String
      result = String::Builder.new
      j = from
      while j < chars.size && result.bytesize < limit && HEX_DIGITS.includes?(chars[j])
        result << chars[j]
        j += 1
      end
      result.to_s
    end

    # Python requires a fixed-width body in a look-behind assertion
    # ("look-behind requires fixed-width pattern"), while PCRE2 10.43+
    # accepts bounded variable look-behinds and alternations of differing
    # widths. Compute each look-behind body's min/max width over the
    # original pattern and reject non-fixed ones with Python's message.
    private def self.validate_lookbehinds(chars : Array(Char)) : String? # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      i = 0
      while i < size
        c = chars[i]
        if c == '\\'
          i += 2
          next
        elsif c == '['
          i = skip_class(chars, i)
          next
        elsif c == '(' && comment_open?(chars, i)
          close = comment_close(chars, i)
          i = close ? close + 1 : size
          next
        elsif lookbehind_open?(chars, i)
          close = matching_paren(chars, i)
          if close
            body = chars[i + 4...close]
            min_w, max_w = regex_width(body)
            if max = max_w
              return "look-behind requires fixed-width pattern" if min_w != max
              return "looks too much behind" if min_w > MAXCODE
            else
              return "look-behind requires fixed-width pattern"
            end
            if inner = validate_lookbehinds(body)
              return inner
            end
            i = close + 1
            next
          end
        end
        i += 1
      end
      nil
    end

    # Whether the '(' at chars[i] opens a look-behind assertion,
    # `(?<=` or `(?<!`.
    private def self.lookbehind_open?(chars : Array(Char), i : Int32) : Bool
      chars[i]? == '(' && chars[i + 1]? == '?' && chars[i + 2]? == '<' &&
        (chars[i + 3]? == '=' || chars[i + 3]? == '!')
    end

    private def self.skip_class(chars : Array(Char), open : Int32) : Int32
      size = chars.size
      i = open + 1
      i += 1 if i < size && chars[i] == '^'
      i += 1 if i < size && chars[i] == ']'
      while i < size
        if chars[i] == '\\'
          i += 2
        elsif chars[i] == ']'
          return i + 1
        else
          i += 1
        end
      end
      size
    end

    private def self.matching_paren(chars : Array(Char), open : Int32) : Int32?
      size = chars.size
      depth = 0
      i = open
      while i < size
        c = chars[i]
        if c == '\\'
          i += 2
          next
        elsif c == '['
          i = skip_class(chars, i)
          next
        elsif c == '(' && comment_open?(chars, i)
          # A comment is no group: skipped whole, or - when it is the group
          # asked about - answered with its own close.
          close = comment_close(chars, i)
          return close if i == open
          i = close ? close + 1 : size
          next
        elsif c == '('
          depth += 1
        elsif c == ')'
          depth -= 1
          return i if depth == 0
        end
        i += 1
      end
      nil
    end

    private def self.regex_width(chars : Array(Char)) : {Int64, Int64?}
      branches = split_alternation(chars)
      return regex_width_sequence(chars) if branches.size <= 1
      alternation_width(branches)
    end

    # The narrowest and widest of the branches of one alternation (nil
    # widest when any branch is unbounded).
    private def self.alternation_width(branches : Array(Array(Char))) : {Int64, Int64?}
      min_w = Int64::MAX
      max_w : Int64? = 0_i64
      branches.each do |branch|
        bmin, bmax = regex_width_sequence(branch)
        min_w = bmin if bmin < min_w
        if bmax.nil?
          max_w = nil
        elsif max_w
          max_w = bmax if bmax > max_w
        end
      end
      {min_w, max_w}
    end

    private def self.split_alternation(chars : Array(Char)) : Array(Array(Char))
      parts = [] of Array(Char)
      start = 0
      depth = 0
      i = 0
      size = chars.size
      while i < size
        c = chars[i]
        if c == '\\'
          i += 2
          next
        elsif c == '['
          i = skip_class(chars, i)
          next
        elsif c == '(' && comment_open?(chars, i)
          close = comment_close(chars, i)
          i = close ? close + 1 : size
          next
        elsif c == '('
          depth += 1
        elsif c == ')'
          depth -= 1
        elsif c == '|' && depth == 0
          parts << chars[start...i]
          start = i + 1
        end
        i += 1
      end
      parts << chars[start...size]
      parts
    end

    private def self.regex_width_sequence(chars : Array(Char)) : {Int64, Int64?}
      size = chars.size
      min_sum = 0_i64
      max_sum : Int64? = 0_i64
      i = 0
      while i < size
        atom_min, atom_max, i = regex_atom_width(chars, i)
        if i < size
          qmin, qmax, new_i = regex_quantifier_width(chars, i, atom_min, atom_max)
          if new_i != i
            atom_min = qmin
            atom_max = qmax
            i = new_i
            i += 1 if i < size && (chars[i] == '?' || chars[i] == '+')
          end
        end
        min_sum += atom_min
        if max_sum && atom_max
          max_sum = max_sum + atom_max
        else
          max_sum = nil
        end
      end
      {min_sum, max_sum}
    end

    private def self.regex_atom_width(chars : Array(Char), i : Int32) : {Int64, Int64?, Int32} # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      c = chars[i]
      case c
      when '('
        close = matching_paren(chars, i)
        return {0_i64, 0_i64, i + 1} unless close
        if i + 1 < size && chars[i + 1] == '?'
          return {0_i64, 0_i64, close + 1} if i + 2 >= size
          case chars[i + 2]
          when ':', 'P', 'i', 'L', 'm', 's', 'x', 'a', 'u', '-'
            if chars[i + 2] == 'P'
              if chars[i + 3]? == '<'
                gt = i + 4
                while gt < close && chars[gt] != '>'
                  gt += 1
                end
                body = gt < close ? chars[(gt + 1)...close] : [] of Char
                mn, mx = regex_width(body)
                return {mn, mx, close + 1}
              else
                return {0_i64, 0_i64, close + 1}
              end
            elsif chars[i + 2].in?('i', 'L', 'm', 's', 'x', 'a', 'u', '-')
              j = i + 2
              while j < close && chars[j] != ':' && chars[j] != ')'
                j += 1
              end
              if j < close && chars[j] == ':'
                mn, mx = regex_width(chars[(j + 1)...close])
                return {mn, mx, close + 1}
              end
              return {0_i64, 0_i64, close + 1}
            else
              mn, mx = regex_width(chars[(i + 3)...close])
              return {mn, mx, close + 1}
            end
          when '=', '!', '<', '#'
            return {0_i64, 0_i64, close + 1}
          when '>'
            mn, mx = regex_width(chars[(i + 3)...close])
            return {mn, mx, close + 1}
          when '('
            # (?(N)yes|no): the wider of its two arms, an absent "no" arm
            # being empty.
            j = i + 3
            while j < close && chars[j] != ')'
              j += 1
            end
            arms = split_alternation(chars[(j + 1)...close])
            arms << [] of Char if arms.size == 1
            mn, mx = alternation_width(arms)
            return {mn, mx, close + 1}
          else
            return {0_i64, nil, close + 1}
          end
        end
        mn, mx = regex_width(chars[(i + 1)...close])
        {mn, mx, close + 1}
      when '['
        {1_i64, 1_i64, skip_class(chars, i)}
      when '\\'
        return {1_i64, 1_i64, i + 1} if i + 1 >= size
        esc = chars[i + 1]
        if "bBAZ".includes?(esc)
          return {0_i64, 0_i64, i + 2}
        end
        consumed = case esc
                   when 'x' then 2 + hex_run(chars, i + 2, 2).size
                   when 'u' then 2 + hex_run(chars, i + 2, 4).size
                   when 'U' then 2 + hex_run(chars, i + 2, 8).size
                   when 'N'
                     if i + 2 < size && chars[i + 2] == '{'
                       j = i + 3
                       while j < size && chars[j] != '}'
                         j += 1
                       end
                       (j < size ? j + 1 : size) - i
                     else
                       2
                     end
                   else 2
                   end
        {1_i64, 1_i64, i + consumed}
      when '^', '$'
        {0_i64, 0_i64, i + 1}
      else
        {1_i64, 1_i64, i + 1}
      end
    end

    private def self.regex_quantifier_width(chars : Array(Char), i : Int32, atom_min : Int64, atom_max : Int64?) : {Int64, Int64?, Int32} # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      c = chars[i]
      case c
      when '*'
        {0_i64, nil, i + 1}
      when '+'
        if atom_max == 0
          {0_i64, 0_i64, i + 1}
        else
          {atom_min, nil, i + 1}
        end
      when '?'
        {0_i64, atom_max, i + 1}
      when '{'
        j = i + 1
        lo_start = j
        while j < size && chars[j].ascii_number?
          j += 1
        end
        has_comma = j < size && chars[j] == ','
        return {atom_min, atom_max, i} if j == lo_start && !has_comma
        min_repeat : Int64 = 0_i64
        max_repeat : Int64?
        if has_comma
          min_repeat = repeat_bound_value(chars[lo_start...j]) unless j == lo_start
          j += 1
          max_start = j
          while j < size && chars[j].ascii_number?
            j += 1
          end
          max_repeat = max_start == j ? nil : repeat_bound_value(chars[max_start...j])
        else
          min_repeat = repeat_bound_value(chars[lo_start...j])
          max_repeat = min_repeat
        end
        return {atom_min, atom_max, i} unless j < size && chars[j] == '}'
        new_min = saturating_width_mul(atom_min, min_repeat)
        new_max = if atom_max && max_repeat
                    saturating_width_mul(atom_max, max_repeat)
                  end
        {new_min, new_max, j + 1}
      else
        {atom_min, atom_max, i}
      end
    end

    private record ClassRangeItem, start : Int32, kind : Symbol, value : Int32, display : String, after : Int32

    # Python rejects a character-class range whose endpoint is a category
    # escape (\d, \w, ...) or whose literal endpoints are reversed
    # ("bad character range a-\\d at position 1"). PCRE2 accepts some of
    # these or reports its own wording, so validate the class ranges over
    # the ORIGINAL pattern text before compiling.
    private def self.validate_class_ranges(chars : Array(Char)) : String? # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      i = 0
      in_class = false
      first_member = false
      negation_allowed = false
      prev : ClassRangeItem? = nil
      while i < size
        c = chars[i]
        unless in_class
          if c == '\\'
            i += 2
          elsif c == '(' && comment_open?(chars, i)
            close = comment_close(chars, i)
            i = close ? close + 1 : size
          elsif c == '['
            in_class = true
            first_member = true
            negation_allowed = true
            prev = nil
            i += 1
          else
            i += 1
          end
          next
        end
        if c == '^' && negation_allowed
          negation_allowed = false
          i += 1
        elsif c == ']' && !first_member
          in_class = false
          prev = nil
          i += 1
        elsif c == '-' && !first_member && i + 1 < size && chars[i + 1] != ']'
          if previous = prev
            following = parse_class_item(chars, i + 1)
            if following.nil?
              i += 1
            else
              if previous.kind == :category || following.kind == :category || previous.value > following.value
                # re reports the range from the end of its token: the two
                # endpoints' own token text, so \N{NAME} counts as the two
                # characters \N that re's tokenizer splits off.
                start = following.after - (previous.display.size + 1 + following.display.size)
                return "bad character range #{previous.display}-#{following.display} at position #{start}"
              end
              prev = nil
              i = following.after
            end
          else
            i += 1
          end
          negation_allowed = false
        else
          item = parse_class_item(chars, i)
          if item
            prev = item
            i = item.after
          else
            i += 1
          end
          first_member = false
          negation_allowed = false
        end
      end
      nil
    end

    private def self.parse_class_item(chars : Array(Char), i : Int32) : ClassRangeItem? # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      if i >= size
        return nil
      end
      c = chars[i]
      if c != '\\'
        return ClassRangeItem.new(i, :literal, c.ord, c.to_s, i + 1)
      end
      return nil if i + 1 >= size
      esc = chars[i + 1]
      if "dDsSwW".includes?(esc)
        return ClassRangeItem.new(i, :category, 0, "\\#{esc}", i + 2)
      end
      case esc
      when 'n' then return ClassRangeItem.new(i, :literal, 10, "\\n", i + 2)
      when 't' then return ClassRangeItem.new(i, :literal, 9, "\\t", i + 2)
      when 'r' then return ClassRangeItem.new(i, :literal, 13, "\\r", i + 2)
      when 'f' then return ClassRangeItem.new(i, :literal, 12, "\\f", i + 2)
      when 'v' then return ClassRangeItem.new(i, :literal, 11, "\\v", i + 2)
      when 'a' then return ClassRangeItem.new(i, :literal, 7, "\\a", i + 2)
      when 'b' then return ClassRangeItem.new(i, :literal, 8, "\\b", i + 2)
      when 'x'
        hex = hex_run(chars, i + 2, 2)
        return ClassRangeItem.new(i, :literal, hex.to_i?(16) || 0, "\\x#{hex}", i + 2 + hex.size)
      when 'u'
        hex = hex_run(chars, i + 2, 4)
        return ClassRangeItem.new(i, :literal, hex.to_i?(16) || 0, "\\u#{hex}", i + 2 + hex.size)
      when 'U'
        hex = hex_run(chars, i + 2, 8)
        return ClassRangeItem.new(i, :literal, hex.to_i?(16) || 0, "\\U#{hex}", i + 2 + hex.size)
      when 'N'
        # \N{NAME} is one literal codepoint. check_name_escape already
        # rejected unknown names, so a lookup miss means nothing to check.
        return nil unless chars[i + 2]? == '{'
        close = i + 3
        while close < size && chars[close] != '}'
          close += 1
        end
        return nil if close >= size
        codepoint = Krikri::UnicodeNames.lookup(chars[(i + 3)...close].join)
        return nil unless codepoint
        return ClassRangeItem.new(i, :literal, codepoint, "\\N", close + 1)
      when '0', '1', '2', '3', '4', '5', '6', '7'
        digits = esc.to_s
        j = i + 2
        while digits.size < 3 && j < size && OCTAL_DIGITS.includes?(chars[j])
          digits += chars[j].to_s
          j += 1
        end
        return ClassRangeItem.new(i, :literal, digits.to_i(8), "\\#{digits}", j)
      end
      ClassRangeItem.new(i, :literal, esc.ord, chars[i, 2].join, i + 2)
    end

    # Translated-pattern char index -> original-pattern char index,
    # through the length-changing rewrites (escapes, inline flags, class
    # members, multiline anchors); an index inside a rewrite maps to the
    # source index of its first char, and later segments keep their delta.
    private def self.source_index(scan : Scan, translated_char_index : Int32) : Int32
      index = translated_char_index
      if rewrites = scan.rewrites
        rewrites.each do |out_start, out_len, source, source_len|
          break if translated_char_index < out_start
          return source if translated_char_index < out_start + out_len
          index = source + source_len + (translated_char_index - out_start - out_len)
        end
      end
      index
    end

    # The index of the '{' opening the real {m,n}/ quantifier whose closing
    # '}' sits at chars[close], or nil (used to tell Python's "multiple
    # repeat" from "nothing to repeat" and to point at the quantifier's own
    # start when PCRE2 reports an unusable quantifier after a brace).
    private def self.quantifier_brace_start(chars : Array(Char), close : Int32) : Int32?
      j = close - 1
      seen_digit = false
      while j >= 0 && chars[j].ascii_number?
        seen_digit = true
        j -= 1
      end
      if j >= 0 && chars[j] == ','
        j -= 1
        while j >= 0 && chars[j].ascii_number?
          seen_digit = true
          j -= 1
        end
      end
      return nil unless j >= 0 && seen_digit && chars[j] == '{' && !(j > 0 && chars[j - 1] == '\\')
      j
    end

    # Full "compile it the way Python would" check: nil when the pattern
    # is valid under Python's own parser AND PCRE2, otherwise the
    # re.error text Python's executor would wrap. Lets a plugin express
    # the scan + compile + translate pipeline as one question instead of
    # repeating its three steps.
    def self.python_error(pattern : String) : String?
      scan = scan(pattern)
      return scan.error if scan.error
      begin
        Regex.new(scan.translated)
        nil
      rescue ex : Regex::Error | ArgumentError
        python_pcre_error(ex.message || "", scan)
      end
    end

    # Translates a PCRE2 compile error (Crystal's wording, " at <byte
    # offset>" suffix) into the re.error text Python's own parser raises
    # for the same pattern, wherever the mapping is exact. PCRE2's
    # offsets count BYTES; Python's re.error positions count CHARACTERS
    # of the pattern as the user wrote it, so the offset goes byte ->
    # translated char -> source char (the \uXXXX/\Uhhhhhhhh rewrites can
    # move it). Cases without an exact mapping keep the PCRE2 wording -
    # still inside the crash wrapper, which is the part users actually
    # script against.
    def self.python_pcre_error(pcre_message : String, scan : Scan) : String
      match = pcre_message.match(/\A(.+) at (\d+)\z/)
      return pcre_message unless match

      text = match[1]
      char_offset = scan.translated.byte_slice(0, match[2].to_i).size
      case text
      when "missing closing parenthesis"                  then missing_paren_error(scan, char_offset)
      when "missing terminating ] for character class"    then unterminated_class_error(scan, char_offset)
      when "unmatched closing parenthesis"                then unbalanced_paren_error(scan, char_offset)
      when "quantifier does not follow a repeatable item" then repeat_error(scan, char_offset)
      when "unrecognized character follows \\"            then bad_escape_error(scan, char_offset)
      when "\\ at end of pattern"                         then end_of_pattern_escape_error(scan, char_offset)
      when "numbers out of order in {} quantifier"        then min_repeat_error(scan, char_offset)
      when "number too big in {} quantifier"              then REPEAT_OVERFLOW_ERROR
      when "length of lookbehind assertion is not limited",
           "lookbehind assertion is not fixed length" then "look-behind requires fixed-width pattern"
      else pcre_message
      end
    end

    private def self.missing_paren_error(scan : Scan, char_offset : Int32) : String
      # Python points at the INNERMOST unterminated '(' - "a(b" at 2,
      # "unmatched (" at 10 - which PCRE2's end-of-pattern offset does
      # not carry; the scan tracked the '(' stack instead.
      position = scan.unclosed_paren || source_index(scan, char_offset)
      "missing ), unterminated subpattern at position #{position}"
    end

    private def self.unterminated_class_error(scan : Scan, char_offset : Int32) : String
      position = scan.open_class_start || source_index(scan, char_offset)
      "unterminated character set at position #{position}"
    end

    private def self.unbalanced_paren_error(scan : Scan, char_offset : Int32) : String
      # Both engines point at the stray ')' itself.
      "unbalanced parenthesis at position #{source_index(scan, char_offset)}"
    end

    private def self.bad_escape_error(scan : Scan, char_offset : Int32) : String
      backslash = source_index(scan, (char_offset - 1).clamp(0, Int32::MAX))
      offending = scan.translated[char_offset]? || ""
      "bad escape \\#{offending} at position #{backslash}"
    end

    private def self.end_of_pattern_escape_error(scan : Scan, char_offset : Int32) : String
      backslash = source_index(scan, (char_offset - 1).clamp(0, Int32::MAX))
      "bad escape (end of pattern) at position #{backslash}"
    end

    private def self.min_repeat_error(scan : Scan, char_offset : Int32) : String
      chars = scan.translated.chars
      j = char_offset - 1
      while j >= 0 && chars[j]? != '{'
        j -= 1
      end
      d = j + 1
      while d < chars.size && !chars[d].ascii_number?
        d += 1
      end
      position = d < chars.size ? source_index(scan, d) : source_index(scan, char_offset)
      "min repeat greater than max repeat at position #{position}"
    end

    # PCRE2 collapses Python's two quantifier errors into one message;
    # the shape of the char before the quantifier tells them apart the
    # way Python's parser does (a quantifier right after a quantifier is
    # "multiple repeat" - except a trailing ? (lazy) or + (possessive,
    # which PCRE2 accepts outright so it never reaches here) - anything
    # else non-repeatable is "nothing to repeat").
    private def self.repeat_error(scan : Scan, char_offset : Int32) : String
      chars = scan.translated.chars
      # PCRE2 reports an unusable brace quantifier at its closing '}', while
      # Python points at the token's own opening '{' - normalize the offset
      # to the quantifier token start before reading what precedes it.
      token_start = char_offset
      if token_start < chars.size && chars[token_start] == '}'
        if start = quantifier_brace_start(chars, token_start)
          token_start = start
        end
      end
      source = source_index(scan, token_start)
      if token_start.zero?
        return "nothing to repeat at position #{source}"
      end
      prev = chars[token_start - 1]
      if prev.in?('*', '+', '?') ||
         (prev == '}' && !quantifier_brace_start(chars, token_start - 1).nil?)
        "multiple repeat at position #{source}"
      else
        "nothing to repeat at position #{source}"
      end
    end
  end
end
