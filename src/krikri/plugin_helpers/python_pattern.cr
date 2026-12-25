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
    WHITESPACE           = " \t\n\r\v\f"
    MULTILINE_LINE_START = "(?:(?<=\\n)|\\A)"
    # PCRE2 refuses a quantifier bound above this ("number too big in {}
    # quantifier"), while Python's re accepts every bound below MAXREPEAT.
    PCRE2_MAX_REPEAT = 65_535_i64
    # PCRE2's 16-bit link size caps a compiled pattern at ~64 KiB; each
    # expanded repeat chunk costs about 4 code units, so stay well below
    # the ~16384-chunk compile ceiling and leave larger bounds to the
    # existing PCRE2 error mapping instead of emitting a huge pattern.
    PCRE2_MAX_REPEAT_CHUNKS = 16_000_i64
    # CPython's re._parser raises OverflowError("the repetition number is
    # too large") for a {m}/{m,n}/{,n} bound >= this (_sre.MAXREPEAT);
    # rejecting it during the scan keeps Python's wording ahead of PCRE2's
    # own "number too big" refusal.
    MAXREPEAT = 4_294_967_295_i64
    # CPython's re._compiler raises "looks too much behind" when a
    # look-behind's fixed width exceeds MAXCODE ((1 << _CODEBITS) - 1,
    # 32-bit codes here, so the same value as MAXREPEAT).
    MAXCODE = 4_294_967_295_i64

    # The scan result: the PCRE2-ready pattern, the first Python-re
    # error the scan can state exactly (nil when none), the innermost
    # unterminated '(' and the '[' of an unterminated character class in
    # original pattern coordinates, and the output rewrites ({output char
    # index, output length, source char index, source length}, including
    # zero-length verbose removals) that map PCRE2 error positions back to
    # source.
    # named_groups maps each `(?P<name>...)` capture to its ordinal, for
    # callers that parse a replacement template's `\g<name>` references.
    # source is the original pattern, used for multiline error positions.
    record Scan, translated : String, error : String?,
      unclosed_paren : Int32?, open_class_start : Int32?,
      rewrites : Array({Int32, Int32, Int32, Int32})?,
      named_groups : Hash(String, Int32), source : String

    private record ClassRangeItem, kind : Symbol, value : Int32, display : String, after : Int32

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
      getter builder : Array(Char)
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
      # Python's (?x) state per nesting level, the source chars it made
      # ignorable (for the width validator) and the literal '{' its
      # whitespace-sensitive quantifier parser left alone.
      property? verbose : Bool
      getter verbose_stack : Array(Bool)
      getter ignored : Array(Bool)
      getter literal_braces : Array(Bool)
      property? saw_ignored : Bool
      # Class-range validation state, advanced token by token as re's
      # parser does so its errors keep source order against other tokens.
      property? class_first_member : Bool
      property? class_negation_allowed : Bool
      property class_prev : ClassRangeItem?
      property class_range_pending : ClassRangeItem?
      property class_atom_start : Int32
      # Output start and capture count at entry of each open group, so its
      # closing ')' yields the atom text and whether it contains captures.
      getter group_atoms : Array({Int32, Int32})
      property last_atom_text : String?
      property? last_atom_has_captures : Bool
      property? last_atom_repeatable : Bool
      property? last_atom_quantified : Bool
      property? last_atom_simple : Bool

      def initialize(pattern : String, multiline_anchors : Bool)
        @chars = pattern.chars
        @size = @chars.size
        @multiline_anchors = multiline_anchors
        @builder = [] of Char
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
        @verbose = false
        @verbose_stack = [] of Bool
        @ignored = Array(Bool).new(@size, false)
        @literal_braces = Array(Bool).new(@size, false)
        @saw_ignored = false
        @class_first_member = false
        @class_negation_allowed = false
        @class_prev = nil
        @class_range_pending = nil
        @class_atom_start = 0
        @group_atoms = [] of {Int32, Int32}
        @last_atom_text = nil
        @last_atom_has_captures = false
        @last_atom_repeatable = false
        @last_atom_quantified = false
        @last_atom_simple = false
      end

      def append(char : Char)
        builder << char
        self.builder_chars += 1
      end

      def clear_atom
        @last_atom_text = nil
        @last_atom_has_captures = false
        @last_atom_repeatable = false
        @last_atom_quantified = false
        @last_atom_simple = false
      end

      def set_atom(text : String, has_captures : Bool, repeatable : Bool, simple : Bool)
        @last_atom_text = text
        @last_atom_has_captures = has_captures
        @last_atom_repeatable = repeatable
        @last_atom_quantified = false
        @last_atom_simple = simple
      end
    end

    def self.scan(pattern : String, multiline_anchors : Bool = false) : Scan
      ctx = Context.new(pattern, multiline_anchors)
      while ctx.index < ctx.size && ctx.error.nil?
        if ctx.in_class?
          scan_class_char(ctx)
        elsif verbose_ignored_start?(ctx)
          scan_verbose_ignored(ctx)
        else
          scan_code_char(ctx)
        end
      end
      if error = ctx.error
        return Scan.new(pattern, finish_error(pattern, error), nil, nil, nil,
          Hash(String, Int32).new, pattern)
      end
      # re's parser raises these before the end-of-parse numbered-condition
      # check, which in turn precedes the compiler's look-behind width errors.
      if ctx.in_class?
        error = "unterminated character set at position #{ctx.class_start}"
        return Scan.new(pattern, finish_error(pattern, error), nil, nil, nil,
          Hash(String, Int32).new, pattern)
      end
      if opened = ctx.paren_stack.last?
        error = "missing ), unterminated subpattern at position #{opened}"
        return Scan.new(pattern, finish_error(pattern, error), nil, nil, nil,
          Hash(String, Int32).new, pattern)
      end
      if error = conditional_reference_error(ctx)
        return Scan.new(pattern, finish_error(pattern, error), nil, nil, nil,
          Hash(String, Int32).new, pattern)
      end
      if error = validate_lookbehinds(validation_chars(ctx))
        return Scan.new(pattern, finish_error(pattern, error), nil, nil, nil,
          Hash(String, Int32).new, pattern)
      end
      translated = String.build do |io|
        ctx.builder.each { |char| io << char }
      end
      rewrites = ctx.rewrites
      Scan.new(translated, nil, ctx.paren_stack.last?,
        ctx.in_class? ? ctx.class_start : nil, rewrites.empty? ? nil : rewrites,
        ctx.named_groups, pattern)
    end

    # CPython's PatternError appends `(line L, column C)` whenever the
    # pattern contains a newline, even when the error position precedes it.
    private def self.finish_error(pattern : String, error : String) : String
      return error unless pattern.includes?('\n')
      match = error.match(/\A(.+) at position (\d+)\z/)
      return error unless match
      position = match[2].to_i
      chars = pattern.chars
      line = 1
      last_newline = -1
      limit = position < chars.size ? position : chars.size
      i = 0
      while i < limit
        if chars[i] == '\n'
          line += 1
          last_newline = i
        end
        i += 1
      end
      "#{error} (line #{line}, column #{position - last_newline})"
    end

    # Verbose mode skips ASCII whitespace and '#' comments only between
    # tokens; inside a class or a quantifier they stay literal.
    private def self.verbose_ignored_start?(ctx : Context) : Bool
      return false unless ctx.verbose?
      char = ctx.chars[ctx.index]
      char == '#' || WHITESPACE.includes?(char)
    end

    # Drops the ignored source span from the PCRE2 text and records a
    # zero-length rewrite so later PCRE2 offsets still map to source.
    private def self.scan_verbose_ignored(ctx : Context)
      chars = ctx.chars
      start = ctx.index
      i = start
      if chars[start] == '#'
        i += 1
        while i < ctx.size
          case chars[i]
          when '\\'
            # re's tokenizer reads a backslash with the next char, so an
            # escaped newline does not end a verbose comment.
            if i + 1 >= ctx.size
              ctx.error = "bad escape (end of pattern) at position #{i}"
              return
            end
            i += 2
          when '\n'
            i += 1
            break
          else
            i += 1
          end
        end
      else
        while i < ctx.size && WHITESPACE.includes?(chars[i])
          i += 1
        end
      end
      (start...i).each { |index| ctx.ignored[index] = true }
      ctx.saw_ignored = true
      ctx.rewrites << {ctx.builder_chars, 0, start, i - start}
      ctx.index = i
    end

    # The pattern chars the width/look-behind walkers should see: verbose
    # ignorables removed and a literal '{' left by a whitespace-sensitive
    # quantifier parse escaped so it stays literal there too.
    private def self.validation_chars(ctx : Context) : Array(Char)
      return ctx.chars unless ctx.saw_ignored?
      result = [] of Char
      ctx.chars.each_with_index do |char, index|
        next if ctx.ignored[index]
        result << '\\' if ctx.literal_braces[index]
        result << char
      end
      result
    end

    # One character inside an unterminated-so-far character class:
    # escapes check (and may rewrite) exactly as outside, ']' closes
    # the class, anything else copies raw. Ranges are checked as each
    # range endpoint token is read, matching re's parse order.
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
        text = ctx.builder[ctx.class_atom_start...ctx.builder_chars].join
        ctx.set_atom(text, false, true, true)
        return
      when '['
        # Python has no POSIX character classes inside a class: the inner
        # '[' is a literal member. Escape it so PCRE2 does not read the
        # following [:name:]/[.x.]/[=x=] as POSIX syntax.
        emit_escape(ctx, 1, "\\[", i)
      else
        ctx.append(chars[i])
        ctx.index += 1
      end
      validate_class_token(ctx, i)
    end

    # Advances the class-range state for the member token starting at
    # chars[token_start]. Mirrors re._parser's class loop, which reads the
    # token after '-' and then validates the range, so error order follows
    # the source as it does in CPython.
    private def self.validate_class_token(ctx : Context, token_start : Int32) # ameba:disable Metrics/CyclomaticComplexity
      chars = ctx.chars
      if pending = ctx.class_range_pending
        ctx.class_range_pending = nil
        if following = parse_class_item(chars, token_start)
          if pending.kind == :category || following.kind == :category ||
             pending.value > following.value
            # re reports the range from the end of its token: the two
            # endpoints' own token text, so \N{NAME} counts as the two
            # characters \N that re's tokenizer splits off.
            start = following.after - (pending.display.size + 1 + following.display.size)
            ctx.error = "bad character range #{pending.display}-#{following.display} at position #{start}"
            return
          end
        end
        ctx.class_prev = nil
        ctx.class_negation_allowed = false
        return
      end

      char = chars[token_start]
      if char == '^' && ctx.class_negation_allowed?
        ctx.class_negation_allowed = false
        return
      end
      if char == '-' && !ctx.class_first_member? &&
         token_start + 1 < ctx.size && chars[token_start + 1] != ']'
        if previous = ctx.class_prev
          ctx.class_range_pending = previous
          ctx.class_prev = nil
        end
        ctx.class_negation_allowed = false
        return
      end
      if item = parse_class_item(chars, token_start)
        ctx.class_prev = item
        ctx.class_first_member = false
        ctx.class_negation_allowed = false
      end
    end

    # One character outside any character class: escapes, class open,
    # group open/close, quantifiers and plain atoms.
    private def self.scan_code_char(ctx : Context) # ameba:disable Metrics/CyclomaticComplexity
      chars = ctx.chars
      i = ctx.index
      case chars[i]
      when '\\'
        ctx.at_start = false
        atom_start = ctx.builder_chars
        consumed, err, replacement = check_escape(ctx, chars, i, false)
        if err
          ctx.error = err
          return
        end
        emit_escape(ctx, consumed, replacement, i)
        repeatable = !"AbBZ".includes?(chars[i + 1])
        ctx.set_atom(ctx.builder[atom_start...ctx.builder_chars].join,
          false, repeatable, true)
      when '['
        ctx.at_start = false
        open_class(ctx)
      when '('
        scan_group(ctx)
      when ')'
        ctx.at_start = false
        if ctx.paren_stack.empty?
          ctx.error = "unbalanced parenthesis at position #{i}"
          return
        end
        if opened = ctx.paren_stack.pop?
          ctx.lookbehind_floors.pop? if lookbehind_open?(chars, opened)
        end
        if capture = ctx.paren_captures.pop?
          ctx.open_groups.delete(capture)
        end
        # pop? would treat a restored `false` as a missing entry, leaking
        # verbose mode out of a (?x:...) scope opened outside verbose mode.
        ctx.verbose = ctx.verbose_stack.pop
        ctx.append(')')
        ctx.index += 1
        if group = ctx.group_atoms.pop?
          start_out, captures_before = group
          text = ctx.builder[start_out...ctx.builder_chars].join
          ctx.set_atom(text, ctx.group_count > captures_before, true, false)
        else
          ctx.clear_atom
        end
      when '{'
        ctx.at_start = false
        scan_brace_quantifier(ctx, i)
      when '*', '+', '?'
        ctx.at_start = false
        if error = quantifier_item_error(ctx, i)
          ctx.error = error
          return
        end
        suffix = quantifier_suffix_len(chars, i + 1)
        append_source(ctx, i, 1 + suffix)
        ctx.index = i + 1 + suffix
        ctx.last_atom_quantified = true
      when '^'
        ctx.at_start = false
        atom_start = ctx.builder_chars
        if ctx.multiline_anchors?
          emit_multiline_line_start(ctx)
        else
          ctx.append(chars[i])
          ctx.index += 1
        end
        ctx.set_atom(ctx.builder[atom_start...ctx.builder_chars].join, false, false, false)
      when '$'
        ctx.at_start = false
        ctx.append(chars[i])
        ctx.index += 1
        ctx.set_atom("$", false, false, false)
      when '|'
        ctx.at_start = false
        ctx.append(chars[i])
        ctx.index += 1
        ctx.clear_atom
      else
        ctx.at_start = false
        ctx.append(chars[i])
        ctx.index += 1
        ctx.set_atom(chars[i].to_s, false, true, true)
      end
    end

    private def self.quantifier_item_error(ctx : Context, token_start : Int32) : String?
      if ctx.last_atom_text.nil? || !ctx.last_atom_repeatable?
        "nothing to repeat at position #{token_start}"
      elsif ctx.last_atom_quantified?
        "multiple repeat at position #{token_start}"
      end
    end

    private def self.quantifier_suffix_len(chars : Array(Char), index : Int32) : Int32
      index < chars.size && (chars[index] == '?' || chars[index] == '+') ? 1 : 0
    end

    private def self.append_source(ctx : Context, start : Int32, length : Int32)
      length.times { |offset| ctx.builder << ctx.chars[start + offset] }
      ctx.builder_chars += length
    end

    private def self.append_text(ctx : Context, text : String)
      text.each_char { |char| ctx.builder << char }
      ctx.builder_chars += text.size
    end

    private record BraceQuantifier, end_index : Int32, min_digits : Array(Char), max_digits : Array(Char)?

    # Parses the brace quantifier starting at chars[open] as re._parser
    # does: nil/nil for a literal '{' (no '}', non-digit junk, empty {}),
    # nil/error for bounds re rejects (>= MAXREPEAT, then min > max), and
    # the quantifier otherwise. A leading comma means min 0 and an absent
    # max means unbounded.
    private def self.parse_brace_quantifier(chars : Array(Char), open : Int32) : {BraceQuantifier?, String?} # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      return {nil, nil} if open + 1 >= size || chars[open + 1] == '}'
      j = open + 1
      lo_start = j
      while j < size && chars[j].ascii_number?
        j += 1
      end
      lo_digits = chars[lo_start...j]
      max_digits : Array(Char)? = nil
      if j < size && chars[j] == ','
        j += 1
        hi_start = j
        while j < size && chars[j].ascii_number?
          j += 1
        end
        hi_digits = chars[hi_start...j]
        max_digits = hi_digits.empty? ? nil : hi_digits
      elsif !lo_digits.empty?
        max_digits = lo_digits
      end
      return {nil, nil} unless j < size && chars[j] == '}'

      lo_overflow = !lo_digits.empty? && repeat_bound_atleast?(lo_digits, MAXREPEAT)
      hi_overflow = max_digits.try { |digits| repeat_bound_atleast?(digits, MAXREPEAT) } || false
      return {nil, REPEAT_OVERFLOW_ERROR} if lo_overflow || hi_overflow
      if !lo_digits.empty? && (max = max_digits) &&
         repeat_bound_greater?(lo_digits, max)
        return {nil, "min repeat greater than max repeat at position #{open + 1}"}
      end
      {BraceQuantifier.new(j + 1, lo_digits, max_digits), nil}
    end

    private def self.scan_brace_quantifier(ctx : Context, open : Int32)
      chars = ctx.chars
      spec, error = parse_brace_quantifier(chars, open)
      if error
        ctx.error = error
        return
      end
      unless spec
        if ctx.verbose?
          ctx.literal_braces[open] = true
          ctx.saw_ignored = true
          atom_start = ctx.builder_chars
          append_rewritten(ctx, "\\{", open, 1)
          ctx.index += 1
          ctx.set_atom(ctx.builder[atom_start...ctx.builder_chars].join, false, true, true)
        else
          ctx.append('{')
          ctx.index += 1
          ctx.set_atom("{", false, true, true)
        end
        return
      end
      suffix = quantifier_suffix_len(chars, spec.end_index)
      if error = quantifier_item_error(ctx, open)
        ctx.error = error
        return
      end
      ctx.last_atom_quantified = true
      if spec.min_digits.empty? && spec.max_digits.nil?
        # PCRE2 reads `{,}` as those four literal chars where re's parser
        # reads the unbounded {0,MAXREPEAT} quantifier.
        out_start = ctx.builder_chars
        append_text(ctx, "*#{suffix > 0 ? chars[spec.end_index].to_s : ""}")
        source_len = spec.end_index + suffix - open
        out_len = ctx.builder_chars - out_start
        ctx.rewrites << {out_start, out_len, open, source_len} unless out_len == source_len
        ctx.index = spec.end_index + suffix
        return
      end
      if repeat_over_pcre2_cap?(spec) && rewrite_high_repeat(ctx, open, spec, suffix)
        ctx.index = spec.end_index + suffix
        return
      end
      end_index = spec.end_index + suffix
      append_source(ctx, open, end_index - open)
      ctx.index = end_index
    end

    private def self.digits_value(digits : Array(Char)) : Int64
      return 0_i64 if digits.empty?
      repeat_bound_value(digits)
    end

    private def self.repeat_over_pcre2_cap?(spec : BraceQuantifier) : Bool
      return true if digits_value(spec.min_digits) > PCRE2_MAX_REPEAT
      if max = spec.max_digits
        digits_value(max) > PCRE2_MAX_REPEAT
      else
        false
      end
    end

    # PCRE2 caps a literal quantifier at 65535 while Python accepts any
    # bound below MAXREPEAT. For a single-token atom (no captures to
    # renumber) expand {m,n} into chunks whose sum and slack match, each
    # bound within PCRE2's cap; a lazy/possessive suffix applies to the
    # optional chunks (or the unbounded tail) only.
    private def self.rewrite_high_repeat(ctx : Context, open : Int32, spec : BraceQuantifier, suffix_len : Int32) : Bool # ameba:disable Metrics/CyclomaticComplexity
      return false unless ctx.last_atom_simple? && !ctx.last_atom_has_captures?
      atom = ctx.last_atom_text
      return false unless atom
      min = digits_value(spec.min_digits)
      max = spec.max_digits.try { |digits| digits_value(digits) }
      fixed_chunks = (min + PCRE2_MAX_REPEAT - 1) // PCRE2_MAX_REPEAT
      slack_chunks = if maximum = max
                       (maximum - min + PCRE2_MAX_REPEAT - 1) // PCRE2_MAX_REPEAT
                     else
                       0_i64
                     end
      return false if fixed_chunks + slack_chunks > PCRE2_MAX_REPEAT_CHUNKS
      chunks = [] of {Int64, Int64}
      remaining = min
      while remaining > PCRE2_MAX_REPEAT
        chunks << {PCRE2_MAX_REPEAT, PCRE2_MAX_REPEAT}
        remaining -= PCRE2_MAX_REPEAT
      end
      chunks << {remaining, remaining} if remaining > 0
      if maximum = max
        slack = maximum - min
        while slack > PCRE2_MAX_REPEAT
          chunks << {0_i64, PCRE2_MAX_REPEAT}
          slack -= PCRE2_MAX_REPEAT
        end
        chunks << {0_i64, slack} if slack > 0
      end
      suffix = suffix_len > 0 ? ctx.chars[spec.end_index].to_s : ""
      out_start = ctx.builder_chars
      first = true
      chunks.each do |chunk_min, chunk_max|
        unless first
          append_text(ctx, atom)
        end
        first = false
        if chunk_min == chunk_max
          append_text(ctx, "{#{chunk_min}}")
        else
          append_text(ctx, "{#{chunk_min},#{chunk_max}}#{suffix}")
        end
      end
      if max.nil?
        append_text(ctx, atom)
        append_text(ctx, "*#{suffix}")
      end
      out_len = ctx.builder_chars - out_start
      source_len = spec.end_index + suffix_len - open
      ctx.rewrites << {out_start, out_len, open, source_len} unless out_len == source_len
      true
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
      text.each_char { |char| ctx.builder << char }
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
      ctx.class_atom_start = ctx.builder_chars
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
        ctx.class_first_member = false
        ctx.class_negation_allowed = false
        ctx.class_prev = parse_class_item(chars, i + 1)
        ctx.class_range_pending = nil
        return
      end
      # ']' as the first class member (after an optional ^) is
      # literal, exactly as Python's tokenizer treats it
      ctx.in_class = true
      ctx.class_start = i
      j = i + 1
      had_caret = false
      if chars[j]? == '^'
        had_caret = true
        j += 1
      end
      first_close = false
      if chars[j]? == ']'
        first_close = true
        j += 1
      end
      while i < j
        ctx.append(chars[i])
        i += 1
      end
      ctx.index = i
      ctx.class_first_member = true
      ctx.class_negation_allowed = !had_caret
      ctx.class_prev = nil
      ctx.class_range_pending = nil
      if first_close
        member = ctx.class_start + 1 + (had_caret ? 1 : 0)
        ctx.class_prev = parse_class_item(chars, member)
        ctx.class_first_member = false
        ctx.class_negation_allowed = false
      end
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
          scan_comment_group(ctx)
          return
        end
        if marker == '('
          ctx.at_start = false
          out_start = ctx.builder_chars
          ctx.paren_stack << i
          ctx.paren_captures << nil
          ctx.verbose_stack << ctx.verbose?
          ctx.group_atoms << {out_start, ctx.group_count}
          ctx.clear_atom
          scan_conditional(ctx, i)
          return
        end
        ctx.at_start = false
        if marker == 'P' && i + 3 < size && chars[i + 3] == '<'
          before = ctx.group_count
          gt = parse_named_group(ctx, i)
          return if ctx.error
          return unless gt
          close = gt + 1
          out_start = ctx.builder_chars
          ctx.paren_stack << i
          ctx.verbose_stack << ctx.verbose?
          ctx.group_atoms << {out_start, before}
          ctx.clear_atom
          ordinal = ctx.group_count
          ctx.paren_captures << ordinal
          ctx.open_groups << ordinal
          append_source(ctx, i, close - i)
          ctx.index = close
          return
        elsif marker == 'P' && i + 3 < size && chars[i + 3] == '='
          close = validate_named_backref(ctx, i)
          return if ctx.error
          return unless close
          out_start = ctx.builder_chars
          append_source(ctx, i, close - i + 1)
          ctx.index = close + 1
          ctx.set_atom(ctx.builder[out_start...ctx.builder_chars].join, false, true, false)
          return
        end
        out_start = ctx.builder_chars
        ctx.paren_stack << i
        ctx.verbose_stack << ctx.verbose?
        ctx.group_atoms << {out_start, ctx.group_count}
        ctx.clear_atom
        ctx.paren_captures << nil
        if lookbehind_open?(chars, i)
          # A nested assertion keeps the outermost floor: a group defined
          # anywhere inside that subpattern is still "in the same
          # lookbehind" to Python.
          ctx.lookbehind_floors << (ctx.lookbehind_floors.last? || ctx.group_count)
        end
        prefix_len = marker == '<' ? 4 : 3
        append_source(ctx, i, prefix_len)
        ctx.index = i + prefix_len
      else
        ctx.at_start = false
        out_start = ctx.builder_chars
        ctx.paren_stack << i
        ctx.verbose_stack << ctx.verbose?
        ctx.group_atoms << {out_start, ctx.group_count}
        ctx.clear_atom
        ctx.group_count += 1
        ctx.paren_captures << ctx.group_count
        ctx.open_groups << ctx.group_count
        ctx.append('(')
        ctx.index += 1
      end
    end

    # Python's (?flags) / (?flags:...) inline flag section, including the
    # a/u/L rules for a str pattern and global-flag placement. `u` is
    # dropped (Python str patterns are unicode by default and PCRE2 has no
    # (?u)) and `x` is dropped because the scanner already skipped verbose
    # whitespace/comments the way re's parser does.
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
        add_str = add.to_s
        translated = add_str.delete('u').delete('x')
        ctx.global_ascii = true if add_ascii
        ctx.global_unicode = true if add_unicode
        ctx.verbose = true if add_str.includes?('x')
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
      add_out = add_str.delete('u').delete('x')
      del_out = del_str.delete('x')
      prefix = String.build do |io|
        io << "(?"
        io << add_out
        unless del_out.empty?
          io << '-'
          io << del_out
        end
        io << ':'
      end
      out_start = ctx.builder_chars
      append_rewritten(ctx, prefix, i, j + 1 - i)
      ctx.paren_stack << i
      ctx.paren_captures << nil
      ctx.verbose_stack << ctx.verbose?
      ctx.verbose = (ctx.verbose? || add_str.includes?('x')) && !del_str.includes?('x')
      ctx.group_atoms << {out_start, ctx.group_count}
      ctx.clear_atom
      ctx.at_start = false
      ctx.index = j + 1
    end

    # A (?#...) comment: Python skips it to its own ')' without ever
    # opening a group. PCRE2 ends a comment at the first ')' even when
    # Python's escaped one does not, so the body is blanked in the PCRE2
    # text: a comment never changes what a pattern matches, and blanking
    # keeps every char index.
    private def self.scan_comment_group(ctx : Context)
      i = ctx.index
      close = comment_close(ctx.chars, i)
      unless close
        ctx.error = "missing ), unterminated comment at position #{i}"
        return
      end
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

    private def self.parse_named_group(ctx : Context, i : Int32) : Int32?
      chars = ctx.chars
      size = ctx.size
      name_start = i + 4
      j = name_start
      while j < size && chars[j] != '>'
        j += 1
      end
      if j >= size
        ctx.error = j == name_start ? "missing group name at position #{name_start}" : "missing >, unterminated name at position #{name_start}"
        return nil
      end
      name = chars[name_start...j].join
      if name.empty?
        ctx.error = "missing group name at position #{name_start}"
        return nil
      end
      unless identifier_name?(name)
        ctx.error = "bad character in group name '#{name}' at position #{name_start}"
        return nil
      end
      ctx.group_count += 1
      ordinal = ctx.group_count
      if previous = ctx.named_groups[name]?
        ctx.error = "redefinition of group name '#{name}' as group #{ordinal}; was group #{previous} at position #{name_start}"
        return nil
      end
      ctx.named_groups[name] = ordinal
      j
    end

    private def self.validate_named_backref(ctx : Context, i : Int32) : Int32?
      chars = ctx.chars
      size = ctx.size
      name_start = i + 4
      j = name_start
      while j < size && chars[j] != ')'
        j += 1
      end
      if j >= size
        ctx.error = j == name_start ? "missing group name at position #{name_start}" : "missing ), unterminated name at position #{name_start}"
        return nil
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
      ctx.error ? nil : j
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

    private def self.parse_class_item(chars : Array(Char), i : Int32) : ClassRangeItem? # ameba:disable Metrics/CyclomaticComplexity
      size = chars.size
      if i >= size
        return nil
      end
      c = chars[i]
      if c != '\\'
        return ClassRangeItem.new(:literal, c.ord, c.to_s, i + 1)
      end
      return nil if i + 1 >= size
      esc = chars[i + 1]
      if "dDsSwW".includes?(esc)
        return ClassRangeItem.new(:category, 0, "\\#{esc}", i + 2)
      end
      case esc
      when 'n' then return ClassRangeItem.new(:literal, 10, "\\n", i + 2)
      when 't' then return ClassRangeItem.new(:literal, 9, "\\t", i + 2)
      when 'r' then return ClassRangeItem.new(:literal, 13, "\\r", i + 2)
      when 'f' then return ClassRangeItem.new(:literal, 12, "\\f", i + 2)
      when 'v' then return ClassRangeItem.new(:literal, 11, "\\v", i + 2)
      when 'a' then return ClassRangeItem.new(:literal, 7, "\\a", i + 2)
      when 'b' then return ClassRangeItem.new(:literal, 8, "\\b", i + 2)
      when 'x'
        hex = hex_run(chars, i + 2, 2)
        return ClassRangeItem.new(:literal, hex.to_i?(16) || 0, "\\x#{hex}", i + 2 + hex.size)
      when 'u'
        hex = hex_run(chars, i + 2, 4)
        return ClassRangeItem.new(:literal, hex.to_i?(16) || 0, "\\u#{hex}", i + 2 + hex.size)
      when 'U'
        hex = hex_run(chars, i + 2, 8)
        return ClassRangeItem.new(:literal, hex.to_i?(16) || 0, "\\U#{hex}", i + 2 + hex.size)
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
        return ClassRangeItem.new(:literal, codepoint, "\\N", close + 1)
      when '0', '1', '2', '3', '4', '5', '6', '7'
        digits = esc.to_s
        j = i + 2
        while digits.size < 3 && j < size && OCTAL_DIGITS.includes?(chars[j])
          digits += chars[j].to_s
          j += 1
        end
        return ClassRangeItem.new(:literal, digits.to_i(8), "\\#{digits}", j)
      end
      ClassRangeItem.new(:literal, esc.ord, chars[i, 2].join, i + 2)
    end

    # Translated-pattern char index -> original-pattern char index,
    # through length-changing rewrites (escapes, inline flags, class
    # members, multiline anchors, emitted repeat chunks) and zero-length
    # ones (removed verbose whitespace/comments); an index inside a
    # rewrite maps to the source index of its first char, and later
    # segments keep their delta.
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
      # Python-valid bounds over PCRE2's cap that the translator could not
      # chunk (complex atoms or past its size ceiling) reach the too-big
      # mapping; Python's overflow wording is still the closest.
      mapped = case text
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
               else
                 return pcre_message
               end
      finish_error(scan.source, mapped)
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
