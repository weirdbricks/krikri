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
  # escapes itself, which is NOT the failure ansible would report).
  module JsonSurrogateRefusal
    extend self

    # The refusal's message prefix and the help paragraph ansible's
    # AnsibleRuntimeError carries with it (Display folds single-line help
    # onto the cause record; see PluginFailure.value_record's nil-obj
    # shape and TaskExecutor's task_error_chain).
    PREFIX = "Refusing to deserialize an invalid UTF8 string value: "
    HELP   = "This check can be disabled with the `MODULE_STRICT_UTF8_RESPONSE` setting."

    # The refusal detail for *text*, or nil when no string literal in
    # *text* carries a lone-surrogate escape. *limit* bounds the scan to
    # the first `limit` BYTES - the from_json caller passes the first
    # value's byte length, because ansible's decoder only checks the value
    # scan_once returned: a surrogate in the trailing data after it (the
    # `123 "\ud800"` shape) never decodes, so the refusal must not report
    # it (live-verified vs ansible-core 2.21.6).
    #
    # Positions are counted in the decoded string's CHARACTERS (each valid
    # multi-byte sequence before the run counts once), matching CPython's
    # UnicodeEncodeError; a run of one prints the lone surrogate's own
    # escape, a longer run the plain range.
    def refusal_detail(text : String, limit : Int32? = nil) : String?
      # A lone surrogate can only arrive as a `\uXXXX` escape here (raw
      # surrogate characters in the input are a different failure path -
      # Crystal's parser carries them through as invalid UTF-8 bytes), so
      # a document without any `\u` sequence skips the scan entirely.
      return nil unless text.includes?("\\u")
      bytes = text.to_slice
      size = limit || bytes.size
      scan_for_refusal(bytes, size)
    end

    private def scan_for_refusal(bytes : Bytes, size : Int32) : String? # ameba:disable Metrics/CyclomaticComplexity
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
            elsif byte == '\\'.ord.to_u8 && i + 1 < size
              escape = bytes[i + 1]
              if escape == 'u'.ord.to_u8 && i + 5 < size && (code = hex4(bytes, i + 2))
                if code >= 0xD800 && code <= 0xDBFF && i + 11 < size &&
                   bytes[i + 6] == '\\'.ord.to_u8 && bytes[i + 7] == 'u'.ord.to_u8 &&
                   (low = hex4(bytes, i + 8)) && low >= 0xDC00 && low <= 0xDFFF
                  return surrogate_refusal_detail(run_start, run_count, first_code) if run_start
                  decoded_pos += 1
                  i += 12
                  next
                elsif code >= 0xD800 && code <= 0xDFFF
                  if run_start.nil?
                    run_start = decoded_pos
                    first_code = code
                    run_count = 1
                  else
                    run_count += 1
                  end
                  decoded_pos += 1
                  i += 6
                  next
                else
                  return surrogate_refusal_detail(run_start, run_count, first_code) if run_start
                  decoded_pos += 1
                  i += 6
                  next
                end
              end
              return surrogate_refusal_detail(run_start, run_count, first_code) if run_start
              decoded_pos += 1
              i += 2
            else
              return surrogate_refusal_detail(run_start, run_count, first_code) if run_start
              decoded_pos += 1
              i += utf8_char_length(bytes, i, size)
            end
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
