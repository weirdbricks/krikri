require "big"
require "json"
require "./param_sentinels"

module Krikri
  # The bigint-aware JSON parse for module (plugin) wire results.
  #
  # A plugin's stdout is parsed into the JSON::Any tree everything
  # downstream (registered variables, templating, filters, display)
  # carries - and JSON::Any's raw union tops out at Int64, so plain
  # JSON.parse raises "Invalid Int64" the moment a module returns a
  # wider integer (an RSA modulus, an EC coordinate, a big certificate
  # serial number - the exact bytes the real modules print). This parser
  # first rewrites every integer literal that does not fit Int64 into
  # the BIGINT_SENTINEL_PREFIX-marked decimal string (quoted, with the
  # marker escaped) and then lets plain JSON.parse build the tree, so
  # the wide value arrives as a marked string that every renderer taught
  # about the sentinel prints back as bare unquoted digits - the text
  # Ansible's Python ints produce.
  #
  # The rewrite is a small scanner rather than a pull-parser walk:
  # JSON::PullParser lexes wide integers fine, but its `skip` desyncs the
  # token buffer inside nested containers (the next object key comes
  # back stale), so a manual tree build over it is not trustworthy. The
  # scanner walks the text once, tracks JSON string literals (with
  # escapes) so a number inside a string is never touched, and rewrites
  # only bare `-digits` tokens; anything with a fraction or exponent is
  # a float and goes through verbatim. Behavior otherwise mirrors
  # JSON.parse exactly - same tree shapes, last-wins duplicate keys, and
  # identical errors (the rewrite only ever ADDS quoting around digits),
  # so the callers' rescue paths keep working unchanged.
  module BigJson
    # CPython's json.loads decodes nested containers recursively and accepts
    # up to 9998 levels before RecursionError (live-verified against
    # ansible-core 2.21.6's Python 3.13). Crystal's JSON::Parser caps at 512
    # by default, so valid deeply-nested documents ansible parses fell into
    # from_json's error path (issue #3800).
    MAX_NESTING = 9998

    # Distinct from JSON::ParseException so from_json's syntax-error path
    # does not rewrite a nesting overflow as a bogus "Expecting value".
    class NestingTooDeepError < Exception
    end

    # Parses JSON from an external producer (module/plugin stdout, a
    # user-supplied JSON document). With *escape_user_strings* (the
    # controller's default for plugin/module results) every raw string
    # value has marker-namespace characters escaped (issue #3622), while
    # the double-U+E000 plugin markers written by a krikri plugin process
    # are translated to their single-U+E000 wire form. *plugin_markers*
    # leaves the plugin markers as-is and skips user escaping - used by a
    # plugin process parsing its Python module's stdout, whose raw strings
    # will be escaped once by the controller's own parse of the plugin
    # result.
    def self.parse(text : String, escape_user_strings : Bool = false,
                   plugin_markers : Bool = false) : JSON::Any
      parser = JSON::Parser.new(quote_wide_ints(text))
      parser.max_nesting = MAX_NESTING
      parsed = begin
        parser.parse
      rescue ex : JSON::ParseException
        if message = ex.message
          raise NestingTooDeepError.new(message) if message.starts_with?("Nesting of ")
        end
        raise ex
      end
      if escape_user_strings || !plugin_markers
        parsed = finalize_marker_strings(parsed, escape_user_strings, plugin_markers)
      end
      plugin_markers ? parsed : Krikri.restore_nonfinite_json(parsed)
    end

    private def self.finalize_marker_strings(value : JSON::Any, escape_user_strings : Bool,
                                             plugin_markers : Bool) : JSON::Any
      case raw = value.raw
      when String
        if raw.starts_with?(Krikri::PLUGIN_BIGINT_SENTINEL_PREFIX)
          return JSON::Any.new(raw) if plugin_markers
          digits = raw[Krikri::PLUGIN_BIGINT_SENTINEL_PREFIX.size..]
          return JSON::Any.new(Krikri::BIGINT_SENTINEL_PREFIX + digits) if digits.matches?(/\A-?(?:0|[1-9]\d*)\z/)
        elsif raw.starts_with?(Krikri::PLUGIN_NONFINITE_FLOAT_PREFIX)
          return JSON::Any.new(raw) if plugin_markers
          return JSON::Any.new(Krikri::NONFINITE_FLOAT_PREFIX + raw[Krikri::PLUGIN_NONFINITE_FLOAT_PREFIX.size..])
        end
        escape_user_strings ? JSON::Any.new(Krikri.escape_user_markers(raw)) : value
      when Array
        JSON::Any.new(raw.map { |item| finalize_marker_strings(item, escape_user_strings, plugin_markers) })
      when Hash
        h = Hash(String, JSON::Any).new(initial_capacity: raw.size)
        raw.each do |k, v|
          out_key = if escape_user_strings && !k.includes?('\u{0}')
                      Krikri.escape_user_markers(k)
                    else
                      k
                    end
          h[out_key] = finalize_marker_strings(v, escape_user_strings, plugin_markers)
        end
        JSON::Any.new(h)
      else
        value
      end
    end

    # An integer literal wider than 18 digits MIGHT exceed Int64
    # (Int64::MAX is 19 digits); anything shorter never does, so
    # documents without such a run skip the scan entirely.
    private WIDE_INT_HINT = /\d{19,}/

    # Python's json.loads accepts three bare constants anywhere a value
    # may appear - `NaN`, `Infinity`, `-Infinity` (CPython's _json.c
    # scan_once: the 'N'/'I' branches and the `-` prefix; NOT `+Infinity`
    # or any casing variant) - and json.dumps writes a non-finite float
    # back as exactly those bare tokens, so a module wire result or a
    # `| from_json` payload carrying one must PARSE (issue #3111: `{{
    # '{"a": Infinity}' | from_json }}` answered "Expecting value: line 1
    # column 1 (char 0)" - the strict-parse failure falling into
    # PyJson.error_message's scan-clean fallback - where ansible parsed
    # the dict and typed the values float). Strict JSON.parse cannot
    # build those values, so the scan below rewrites each constant into
    # the same E000-prefixed sentinel string the native wire uses for a
    # non-finite Float64 (param_sentinels.cr), and parse restores each
    # one to the real Float64 afterwards - the exact value an
    # expression-evaluated non-finite produces, which every renderer
    # already prints as Infinity/-Infinity/NaN.
    private CONSTANT_HINT = /NaN|Infinity/

    # An exponent can put a short float literal out of Float64 range
    # (`1e309`, `1e-324`); without this the scan would skip the document
    # and leave the overflow to Crystal's JSON.parse.
    private EXPONENT_HINT = /[eE][+-]?\d/

    private def self.needs_rewrite_scan?(text : String) : Bool
      # The regex hints refuse an invalid-UTF-8 subject; a document
      # carrying raw invalid bytes (a from_json input of issue #3853)
      # still needs the scan - the byte walk passes the invalid bytes
      # through unchanged and the parser's lexer replaces them, so the
      # tree matches the old char walk's - run it unconditionally for
      # those.
      return true unless text.valid_encoding?
      (text.size > 18 && text.matches?(WIDE_INT_HINT)) ||
        text.matches?(CONSTANT_HINT) || text.matches?(EXPONENT_HINT)
    end

    # Byte-level scanning throughout: `String#[]` takes a CHAR index and
    # walks from the start to find it, so indexing a 600 KB async job file
    # (apt output with any non-ASCII byte disables the single-byte fast
    # path) char-by-char was O(n^2) - minutes of 100% CPU per file.
    # JSON syntax is ASCII, so scanning bytes and copying non-ASCII bytes
    # through unchanged is both correct and linear.
    private QUOTE     = '"'.ord.to_u8
    private BACKSLASH = '\\'.ord.to_u8
    private DASH      = '-'.ord.to_u8
    private DOT       = '.'.ord.to_u8
    private ZERO      = '0'.ord.to_u8
    private NINE      = '9'.ord.to_u8
    private LOWER_E   = 'e'.ord.to_u8
    private UPPER_E   = 'E'.ord.to_u8
    private PLUS      = '+'.ord.to_u8

    private def self.quote_wide_ints(text : String) : String
      return text unless needs_rewrite_scan?(text)

      bytes = text.to_slice
      String.build(bytes.size) do |out_io|
        in_string = false
        escaped = false
        i = 0
        size = bytes.size
        while i < size
          byte = bytes[i]
          if in_string
            out_io.write_byte(byte)
            if escaped
              escaped = false
            elsif byte == BACKSLASH
              escaped = true
            elsif byte == QUOTE
              in_string = false
            end
            i += 1
            next
          end
          if byte == QUOTE
            in_string = true
            out_io.write_byte(byte)
            i += 1
            next
          end
          if (constant_end = constant_token_end(bytes, i))
            # \uE000 escaped, same as the bigint sentinel below: the
            # tree string decodes to NONFINITE_FLOAT_PREFIX + the
            # constant's own spelling.
            out_io << "\"\\uE000\\uE001nonfinite:"
            out_io.write(bytes[i, constant_end - i])
            out_io << '"'
            i = constant_end
            next
          end
          if number_start?(byte)
            i = rewrite_number(bytes, i, out_io)
            next
          end
          out_io.write_byte(byte)
          i += 1
        end
      end
    end

    # A `-` or digit starts a number token (the only shapes
    # rewrite_number rewrites; `-Infinity` is consumed by
    # constant_token_end above first).
    private def self.number_start?(byte : UInt8) : Bool
      byte == DASH || ascii_digit?(byte)
    end

    private def self.ascii_digit?(byte : UInt8) : Bool
      byte >= ZERO && byte <= NINE
    end

    # The index just past a `NaN`/`Infinity`/`-Infinity` token at *start*,
    # or nil when none starts there. No word-boundary check: the C
    # scanner matches the bare literal and lets the parser then reject
    # whatever follows it (`NaNx` is NaN plus a missing delimiter), so a
    # boundary here would diverge from that error shape.
    private def self.constant_token_end(bytes : Bytes, start : Int32) : Int32?
      case bytes[start].chr
      when 'N'
        start + 3 if literal_at?(bytes, start + 1, "aN")
      when 'I'
        start + 8 if literal_at?(bytes, start + 1, "nfinity")
      when '-'
        start + 9 if literal_at?(bytes, start + 1, "Infinity")
      end
    end

    # Whether *literal* sits at *start*, fully inside the bytes.
    private def self.literal_at?(bytes : Bytes, start : Int32, literal : String) : Bool
      return false if start + literal.bytesize > bytes.size
      literal.to_slice.each_with_index do |byte, offset|
        return false unless bytes[start + offset] == byte
      end
      true
    end

    # Copies the number token starting at *start* to *out_io*, wrapping it
    # in a sentinel-marked JSON string when it is a bare integer that does
    # not fit Int64. Returns the index just past the token. A `-` with no
    # digit after it starts no JSON number at all: it passes through
    # verbatim so JSON.parse rejects it with its own error, the way
    # CPython's scanner reports it (issue #3802 - a document whose rewrite
    # scan was triggered elsewhere, e.g. by an exponent hint, used to get
    # the lone minus wrapped into a bigint sentinel string and parse).
    private def self.rewrite_number(bytes : Bytes, start : Int32, out_io : IO) : Int32
      i = start
      negative = bytes[i] == DASH
      i += 1 if negative
      if negative && (i >= bytes.size || !ascii_digit?(bytes[i]))
        out_io << '-'
        return start + 1
      end
      digit_start = i
      i = scan_digits(bytes, i)
      digit_text = String.new(bytes[digit_start, i - digit_start])
      digits = negative ? "-#{digit_text}" : digit_text
      i, float = skip_float_tail(bytes, i)

      if float
        out_io << rewrite_float(String.new(bytes[start, i - start]))
      elsif digits.to_i64?
        out_io.write(bytes[start, i - start])
      else
        # \uE000 escaped: JSON.parse decodes it back to the marker char,
        # and the escape keeps the rewrite's own output independent of
        # how a transport handles raw non-ASCII bytes.
        out_io << '"' << "\\uE000\\uE001bigint:" << digits << '"'
      end
      i
    end

    # A grammatically valid float literal whose value overflows IEEE-754
    # double parses as ±inf under Python's json.loads, and one that rounds
    # to zero parses as ±0.0; Crystal's JSON.parse instead raises "Invalid
    # Float64". Only such a well-formed out-of-range literal is rewritten:
    # overflow rides the non-finite sentinel (restored to Float64 infinity,
    # like the bare Infinity constant), underflow becomes the zero text
    # itself. Malformed tokens pass through so JSON.parse keeps reporting
    # its own error.
    private FLOAT_LITERAL = /\A-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?\z/

    private def self.rewrite_float(token : String) : String
      return token unless FLOAT_LITERAL.matches?(token)
      return token unless token.to_f64?.nil?

      negative = token.starts_with?('-')
      if overflows_float?(token)
        "\"\\uE000\\uE001nonfinite:#{negative ? "-Infinity" : "Infinity"}\""
      else
        negative ? "-0.0" : "0.0"
      end
    end

    # Whether a well-formed out-of-range float literal overflows (its
    # magnitude is >= 1) rather than underflowing to zero. The two regimes
    # sit ~300 orders of magnitude apart, so the leading digit's decimal
    # order settles it without expanding a possibly huge exponent.
    private def self.overflows_float?(token : String) : Bool
      mantissa, exp_text = split_float_exponent(token)
      mantissa = mantissa[1..] if mantissa.starts_with?('-')
      dot = mantissa.index('.')
      int_part = dot ? mantissa[0...dot] : mantissa
      frac_part = dot ? mantissa[(dot + 1)..] : ""
      digits = int_part + frac_part
      lead = nil
      digits.each_char_with_index do |char, index|
        unless char == '0'
          lead = index
          break
        end
      end
      return false unless lead
      int_part.size - 1 - lead + BigInt.new(exp_text) >= 0
    end

    private def self.split_float_exponent(token : String) : {String, String}
      if idx = (token.index('e') || token.index('E'))
        {token[0...idx], token[(idx + 1)..]}
      else
        {token, "0"}
      end
    end

    private def self.scan_digits(bytes : Bytes, i : Int32) : Int32
      size = bytes.size
      while i < size && ascii_digit?(bytes[i])
        i += 1
      end
      i
    end

    # Skips the fraction and/or exponent tail of a number token starting
    # at *i*, returning the index past it and whether either was present
    # (either makes the literal a float, never a sentinel candidate). The
    # fraction and a following exponent are consumed TOGETHER: stopping
    # after the fraction re-presented the exponent digits to the main
    # loop as a fresh number token, so a long-exponent float
    # (`1.5e12345678901234567890`) had its exponent wrapped into a
    # sentinel-quoted string and the document stopped being valid JSON.
    private def self.skip_float_tail(bytes : Bytes, i : Int32) : {Int32, Bool}
      size = bytes.size
      float = false
      j = i
      if j < size && bytes[j] == DOT
        float = true
        j = scan_digits(bytes, j + 1)
      end
      if j < size && (bytes[j] == LOWER_E || bytes[j] == UPPER_E)
        float = true
        j += 1
        j += 1 if j < size && (bytes[j] == PLUS || bytes[j] == DASH)
        j = scan_digits(bytes, j)
      end
      {j, float}
    end

    # Exact ordering of a wide integer (the decimal digits of a
    # BIGINT_SENTINEL_PREFIX-marked value, sign included) against a
    # Float64. The naive route - converting the digits to Float64 and
    # using `<=>` - raises "Invalid Float64" the moment the integer
    # overflows Float64's range (a 617-digit RSA modulus), and even in
    # range it would round. Python's int/float comparison is exact
    # arithmetic, so this is too: the float decomposes exactly as
    # mantissa * 2^exponent (Math.frexp is exact for IEEE doubles), both
    # sides are scaled to integers with a BigInt shift, and the compare
    # is a plain digit compare. A magnitude pre-gate on digit count
    # (|big| lies in [10^(d-1), 10^d)) settles everything outside the
    # one-decade band around the float without building a BigInt at all.
    def self.bigint_cmp_float(digits : String, f : Float64) : Int32
      return 0 if f.nan?
      neg = digits.starts_with?('-')
      magnitude_sign_case(neg ? digits[1..] : digits, f, neg)
    end

    # The sign-combining wrapper: compares |big| against |f|, then applies
    # the two operands' signs (like Krikri.bigint_cmp's own sign rule).
    private def self.magnitude_sign_case(mag : String, f : Float64, neg : Bool) : Int32
      return f > 0 ? -1 : 1 if f.infinite?
      return f > 0 ? -1 : (f < 0 ? 1 : 0) if mag == "0"
      return neg ? -1 : 1 if f == 0.0

      mag_cmp = magnitude_cmp_float(mag, f.abs)
      if neg && f < 0
        -mag_cmp
      elsif neg
        -1
      elsif f < 0
        1
      else
        mag_cmp
      end
    end

    # |big| <=> |f| for a nonzero unsigned digit string and a finite
    # positive float.
    private def self.magnitude_cmp_float(mag : String, af : Float64) : Int32
      logf = Math.log10(af)
      return 1 if mag.size - 1 > logf
      return -1 if mag.size < logf

      # Exact band: af = m53 * 2^e with m53 an integer of at most 53 bits
      # (frac * 2^53 is exactly representable, so the to_i64 is lossless).
      bi = BigInt.new(mag)
      frac, exp = Math.frexp(af)
      m53 = (frac * 9007199254740992.0).round.to_i64
      e = exp - 53
      if e >= 0
        bi <=> (BigInt.new(m53) << e)
      else
        (bi << -e) <=> BigInt.new(m53)
      end
    end
  end
end
