require "./surrogate_escape"

module Krikri
  # ansible-core 2.21's profile JSON decoder refuses a decoded string that
  # carries lone surrogates: its `raw_decode`/`object_hook` checks encode
  # every string of the parsed value and wrap the UnicodeEncodeError in an
  # AnsibleRuntimeError ("Refusing to deserialize an invalid UTF8 string
  # value." + the MODULE_STRICT_UTF8_RESPONSE help text). CPython's own
  # json.loads SCANS such a document fine - `\ud800` escapes and even raw
  # surrogate characters parse - so the refusal is the decoder stage's, not
  # a syntax error's.
  #
  # Two callers share the check: the module/plugin wire result path (a
  # Python module's result JSON carrying surrogateescape-decoded text,
  # issue #3630, via PluginHelpers::StrictUtf8Response) and the `from_json`
  # filter (a role piping a JSON document with lone-surrogate escapes into
  # `| from_json`, issue #3801 - Crystal's JSON parser refuses those
  # escapes itself, which is NOT the failure ansible would report). The
  # filter's input can also carry raw invalid-UTF-8 bytes instead of
  # escapes: a DataLoader-style decode (the file lookup) parks each
  # undecodable byte as the engine's surrogateescape twin, and other paths
  # may hand the raw bytes over as-is (issue #3853). Both stand for
  # CPython's lone surrogates, so the scan reports them the same way.
  module JsonSurrogateRefusal
    extend self

    # The engine's surrogateescape twin range (SurrogateEscape::TWIN_BASE
    # + 0..0x7F): a DataLoader-style decode of raw invalid bytes parks each
    # undecodable byte b as U+F780+(b-0x80), the character CPython's own
    # decode would have made the lone surrogate U+DC80+(b-0x80).
    TWIN_HINT = /[\x{F780}-\x{F7FF}]/

    # The refusal's message prefix and the help paragraph ansible's
    # AnsibleRuntimeError carries with it (Display folds single-line help
    # onto the cause record; see PluginFailure.value_record's nil-obj
    # shape and TaskExecutor's task_error_chain).
    PREFIX = "Refusing to deserialize an invalid UTF8 string value: "
    HELP   = "This check can be disabled with the `MODULE_STRICT_UTF8_RESPONSE` setting."

    # The refusal detail for *text*, or nil when no string literal in
    # *text* carries a lone surrogate. *limit* bounds the scan to the
    # first `limit` BYTES - the from_json caller passes the first value's
    # byte length, because ansible's decoder only checks the value
    # scan_once returned: a surrogate in the trailing data after it (the
    # `123 "\ud800"` shape) never decodes, so the refusal must not report
    # it (live-verified vs ansible-core 2.21.6).
    #
    # Positions are counted in the decoded string's CHARACTERS (each valid
    # multi-byte sequence before the run counts once), matching CPython's
    # UnicodeEncodeError; a run of one prints the lone surrogate's own
    # escape, a longer run the plain range.
    def refusal_detail(text : String, limit : Int32? = nil) : String?
      # A lone surrogate arrives in the input text three ways: a `\uXXXX`
      # escape, a surrogateescape twin (issue #3853), or a raw invalid
      # byte. A document carrying none of the three skips the scan
      # entirely; the valid_encoding? pass first keeps the regex - which
      # raises on an invalid subject - off text whose own bytes the scan
      # then reads directly.
      return nil if text.valid_encoding? && !text.includes?("\\u") && !text.matches?(TWIN_HINT)
      bytes = text.to_slice
      size = limit || bytes.size
      scan_for_refusal(bytes, size)
    end

    private def scan_for_refusal(bytes : Bytes, size : Int32) : String?
      i = 0
      while i < size
        if bytes[i] == '"'.ord.to_u8
          i += 1
          decoded_pos = 0
          run_start : Int32? = nil
          run_count = 0
          first_code = 0
          closed = false
          while i < size
            byte = bytes[i]
            if byte == '"'.ord.to_u8
              i += 1
              closed = true
              break
            end
            code, advance = string_unit(bytes, i, size)
            if code
              if run_start.nil?
                run_start = decoded_pos
                first_code = code
                run_count = 1
              else
                run_count += 1
              end
            else
              return surrogate_refusal_detail(run_start, run_count, first_code) if run_start
            end
            decoded_pos += 1
            i += advance
          end
          if run_start && closed
            return surrogate_refusal_detail(run_start, run_count, first_code)
          end
        else
          i += 1
        end
      end
      nil
    end

    # One unit of a string literal at *index* (the closing quote never
    # reaches this): the lone surrogate the unit stands for - nil for a
    # plain character - and the bytes it occupies. Escapes scan like
    # CPython's scanner: a `\uXXXX` surrogate is one character, a high-low
    # pair one character, any other escape one character of two bytes. A
    # raw character is its UTF-8 sequence, the engine's surrogateescape
    # twin (U+F780+(b-0x80), standing for CPython's lone surrogate
    # U+DC80+(b-0x80)), or one raw invalid byte - the two representations
    # of the same undecodable bytes a from_json input can carry (issue
    # #3853).
    private def string_unit(bytes : Bytes, index : Int32, size : Int32) : {Int32?, Int32} # ameba:disable Metrics/CyclomaticComplexity
      byte = bytes[index]
      if byte == '\\'.ord.to_u8
        return {nil, 1} if index + 1 >= size
        escape = bytes[index + 1]
        if escape == 'u'.ord.to_u8 && index + 5 < size && (code = hex4(bytes, index + 2))
          if code >= 0xD800 && code <= 0xDBFF && index + 11 < size &&
             bytes[index + 6] == '\\'.ord.to_u8 && bytes[index + 7] == 'u'.ord.to_u8 &&
             (low = hex4(bytes, index + 8)) && low >= 0xDC00 && low <= 0xDFFF
            return {nil, 12}
          elsif code >= 0xD800 && code <= 0xDFFF
            return {code, 6}
          end
          return {nil, 6}
        end
        return {nil, 2}
      end
      if (twin = twin_unit(bytes, index, size))
        return twin
      end
      if SurrogateEscape.valid_sequence_length(bytes, index).nil?
        # A raw invalid byte: CPython's surrogateescape decode stands it
        # as the lone surrogate U+DC80+(b-0x80), one character of its own.
        return {SurrogateEscape.surrogate_of(byte), 1}
      end
      {nil, utf8_char_length(bytes, index, size)}
    end

    # The engine's surrogateescape twin at *index* - the lone surrogate it
    # stands for and its 3 bytes. A twin U+F780+x decodes from EF 9E/9F +
    # a continuation byte carrying x's low 6 bits and its 7th (issue
    # #3853). nil when the character there is not a twin.
    private def twin_unit(bytes : Bytes, index : Int32, size : Int32) : {Int32, Int32}?
      return nil if index + 2 >= size
      return nil unless bytes[index] == 0xEF_u8
      second = bytes[index + 1]
      return nil unless second == 0x9E_u8 || second == 0x9F_u8
      third = bytes[index + 2]
      return nil unless third >= 0x80_u8 && third <= 0xBF_u8
      low = ((second & 0x01_u8) << 6) | (third & 0x3F_u8)
      {SurrogateEscape.surrogate_of(0x80_u8 + low), 3}
    end

    private def surrogate_refusal_detail(run_start : Int32?, run_count : Int32, first_code : Int32) : String?
      return nil unless start = run_start
      if run_count > 1
        "#{PREFIX}'utf-8' codec can't encode characters in position #{start}-#{start + run_count - 1}: surrogates not allowed"
      else
        "#{PREFIX}'utf-8' codec can't encode character '\\u#{first_code.to_s(16).rjust(4, '0')}' in position #{start}: surrogates not allowed"
      end
    end

    private def hex4(bytes : Bytes, index : Int32) : Int32?
      value = 0
      4.times do |offset|
        digit = hex_digit(bytes[index + offset]?)
        return nil unless digit
        value = (value << 4) | digit
      end
      value
    end

    private def hex_digit(byte : UInt8?) : Int32?
      return nil unless byte
      case byte
      when '0'.ord.to_u8..'9'.ord.to_u8 then (byte - '0'.ord.to_u8).to_i32
      when 'a'.ord.to_u8..'f'.ord.to_u8 then (byte - 'a'.ord.to_u8 + 10).to_i32
      when 'A'.ord.to_u8..'F'.ord.to_u8 then (byte - 'A'.ord.to_u8 + 10).to_i32
      end
    end

    # Advances past the UTF-8 sequence at *index*, clamped to *size* - a
    # raw invalid byte counts as one character, the position CPython's
    # UnicodeEncodeError reports for it.
    private def utf8_char_length(bytes : Bytes, index : Int32, size : Int32) : Int32
      byte = bytes[index]
      length = if byte < 0x80_u8
                 1
               elsif byte < 0xE0_u8
                 2
               elsif byte < 0xF0_u8
                 3
               else
                 4
               end
      remaining = size - index
      Math.min(length, remaining)
    end
  end
end
