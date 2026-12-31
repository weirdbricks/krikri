require "../base_plugin"
require "../json_surrogate_refusal"

module Krikri
  module PluginHelpers
    # ansible-core 2.21 serializes every module's response through its strict
    # profile JSON, which refuses to emit a string that still carries the
    # lone surrogates run_command's `surrogateescape` decode produced for
    # undecodable bytes: instead of a result, the task fails with
    # "Refusing to deserialize an invalid UTF8 string value: ...".
    #
    # A module that hands raw child output (or a raw file) back therefore
    # CANNOT return it, however arbitrary: slurp's armor=false and
    # command/shell's stdout/stderr both fail this way on the same bytes
    # (live-verified vs ansible-core 2.21.6). krikri's plugins would
    # otherwise ship the bytes through the wire's twin encoding, so every
    # such emitter asks this module instead of re-implementing the check.
    module StrictUtf8Response
      extend self

      # CPython decodes with surrogateescape, so every byte the utf-8 codec
      # cannot fold into a valid sequence becomes one lone surrogate
      # character. Its re-encode failure reports the FIRST such run, with
      # positions counted in CHARACTERS (each valid multi-byte sequence
      # before the run counts once), and prints the lone surrogate's own
      # escape when the run is a single character but the plain range when
      # it is longer - "'\udcff' in position 12" vs "in position 12-13".
      def refusal_detail(raw : Bytes) : String?
        start, run, first = encode_error(raw)
        return nil if run.zero?

        if run > 1
          "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode characters in position #{start}-#{start + run - 1}: surrogates not allowed"
        else
          "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode character '\\u#{(0xDC00 | first).to_s(16)}' in position #{start}: surrogates not allowed"
        end
      end

      # The refusal as the task error real reports for it: its msg carries
      # the executor's "Task failed: " brief while the [ERROR] block's own
      # text does not.
      def refusal_result(raw : Bytes) : PluginResult?
        detail = refusal_detail(raw)
        return nil unless detail
        refusal_result_for_detail(detail)
      end

      def json_surrogate_refusal_result(text : String) : PluginResult?
        detail = json_surrogate_refusal(text)
        return nil unless detail
        refusal_result_for_detail(detail)
      end

      # A Python module's result JSON carries lone surrogate `\uXXXX` escapes
      # (json.dumps on a surrogateescape-decoded msg). CPython's strict
      # profile JSON decoder refuses the decoded string, reporting positions
      # in that string's characters (issue #3630). The scan itself lives in
      # Krikri::JsonSurrogateRefusal, shared with the `from_json` filter's
      # own refusal (issue #3801).
      def json_surrogate_refusal(text : String) : String?
        Krikri::JsonSurrogateRefusal.refusal_detail(text)
      end

      private def refusal_result_for_detail(detail : String) : PluginResult
        PluginResult.new(changed: false, failed: true, msg: "Task failed: #{detail}",
          _ansible_error_detail: detail)
      end

      private def encode_error(bytes : Bytes) : {Int32, Int32, UInt8}
        char_index = 0
        index = 0
        while index < bytes.size
          if length = valid_length(bytes, index)
            index += length
            char_index += 1
            next
          end

          start = char_index
          first = bytes[index]
          while index < bytes.size && valid_length(bytes, index).nil?
            index += 1
            char_index += 1
          end
          return {start, char_index - start, first}
        end
        {0, 0, 0_u8}
      end

      # Length of the well-formed UTF-8 sequence starting at `index`, or nil.
      # Stricter than a continuation-byte check alone: CPython also rejects
      # overlong forms and the encoded-surrogate range (0xED 0xA0..0xBF), so a
      # "\xed\xb3\xbf" run is reported as three surrogates, not skipped.
      private def valid_length(bytes : Bytes, index : Int32) : Int32? # ameba:disable Metrics/CyclomaticComplexity
        byte = bytes[index]
        return 1 if byte < 0x80

        if byte.in?(0xC2..0xDF)
          return 2 if continuation?(bytes, index + 1)
        elsif byte.in?(0xE0..0xEF)
          second_low = byte == 0xE0 ? 0xA0 : 0x80
          second_high = byte == 0xED ? 0x9F : 0xBF
          if (second = bytes[index + 1]?) && second.in?(second_low..second_high) && continuation?(bytes, index + 2)
            return 3
          end
        elsif byte.in?(0xF0..0xF4)
          second_low = byte == 0xF0 ? 0x90 : 0x80
          second_high = byte == 0xF4 ? 0x8F : 0xBF
          if (second = bytes[index + 1]?) && second.in?(second_low..second_high) &&
             continuation?(bytes, index + 2) && continuation?(bytes, index + 3)
            return 4
          end
        end
        nil
      end

      private def continuation?(bytes : Bytes, index : Int32) : Bool
        (byte = bytes[index]?) ? byte.in?(0x80..0xBF) : false
      end
    end
  end
end
