require "./python_codecs"
require "./module_crash_wording"

module Krikri
  module PluginHelpers
    # Ansible's file-editing modules (lineinfile, blockinfile) gained an
    # `encoding` option in 2.21: they open the destination in TEXT mode with
    # that codec instead of reading raw bytes. This is the shared codec
    # layer for those plugins, since Crystal has no transcoder of its own:
    # everything krikri manipulates stays UTF-8, and a non-UTF-8 file is
    # converted at the edges.
    #
    # Codec names resolve through PythonCodecs (CPython's registry), so an
    # unknown name fails with the module-crash wording real Ansible shows
    # ("Task failed: Module failed: unknown encoding: <name>"), and an
    # undecodable file fails with CPython's UnicodeDecodeError text - the
    # lineinfile/blockinfile open() uses the strict error handler, not
    # replace's surrogateescape.
    module TextFileIO
      # The failure real Ansible produces for a name CPython has no codec
      # for, or nil when the name resolves.
      def self.unknown_codec_failure(encoding : String) : String?
        return nil if PythonCodecs.known?(encoding)
        "#{ModuleCrashWording::PREFIX}unknown encoding: #{encoding}"
      end

      # Bytes to UTF-8 text: {text, nil}, or {"", failure message} when the
      # content does not decode. The empty value rather than nil keeps every
      # caller on a non-nilable tuple: a failure message is what makes the
      # pair's value meaningless, not its absence.
      def self.decode(bytes : Bytes, encoding : String) : {String, String?} # ameba:disable Metrics/CyclomaticComplexity
        if (failure = unknown_codec_failure(encoding))
          return {"", failure}
        end

        if PythonCodecs.utf8_sig?(encoding)
          has_bom = bytes.size >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf
          peeled = has_bom ? bytes[3..] : bytes
          text = String.new(peeled)
          return {text, nil} if text.valid_encoding?
          return {"", utf8_decode_error(peeled)}
        end

        iconv = PythonCodecs.iconv_name(encoding)
        if iconv == "ascii"
          bytes.each_with_index do |byte, index|
            if byte >= 0x80
              return {"", "'ascii' codec can't decode byte 0x#{byte.to_s(16, precision: 2)} in position #{index}: ordinal not in range(128)"}
            end
          end
          return {String.new(bytes), nil}
        end
        if iconv.nil? || iconv == "utf-8"
          text = String.new(bytes)
          return {text, nil} if text.valid_encoding?
          return {"", utf8_decode_error(bytes)}
        end

        input = IO::Memory.new(bytes)
        output = IO::Memory.new
        error = IO::Memory.new
        status = Process.run("iconv", ["-f", iconv, "-t", "UTF-8"], input: input, output: output, error: error)
        unless status.success?
          if PythonCodecs.iconv_name(encoding).try(&.starts_with?("UTF-16"))
            return {"", utf16_decode_error(bytes, encoding) || codec_decode_error(encoding, bytes)}
          end
          if PythonCodecs.iconv_name(encoding).try(&.starts_with?("UTF-32"))
            return {"", utf32_decode_error(bytes, encoding) || codec_decode_error(encoding, bytes)}
          end
          return {"", codec_decode_error(encoding, bytes)}
        end
        {output.to_s, nil}
      end

      # UTF-8 text to the file's own encoding: {bytes, nil} or
      # {empty bytes, failure message}.
      def self.encode(text : String, encoding : String) : {Bytes, String?}
        if (failure = unknown_codec_failure(encoding))
          return {Bytes.new(0), failure}
        end

        if PythonCodecs.utf8_sig?(encoding)
          out = IO::Memory.new
          out.write(Bytes[0xef, 0xbb, 0xbf])
          out.write(text.to_slice)
          return {out.to_slice, nil}
        end

        iconv = PythonCodecs.iconv_name(encoding)
        if iconv == "ascii"
          out = Bytes.new(text.bytesize)
          written = 0
          text.each_char_with_index do |char, index|
            if char.ord >= 0x80
              return {Bytes.new(0), "'ascii' codec can't encode character '#{python_char_escape(char)}' in position #{index}: ordinal not in range(128)"}
            end
            out[written] = char.ord.to_u8
            written += 1
          end
          return {out[0, written], nil}
        end
        return {text.to_slice, nil} if iconv.nil? || iconv == "utf-8"

        input = IO::Memory.new(text)
        output = IO::Memory.new
        error = IO::Memory.new
        status = Process.run("iconv", ["-f", "UTF-8", "-t", iconv], input: input, output: output, error: error)
        unless status.success?
          return {Bytes.new(0), codec_encode_error(encoding, text)}
        end
        {output.to_slice, nil}
      end

      private def self.utf16_codec_info(bytes : Bytes, encoding : String) : {String, String, Int32}
        iconv = PythonCodecs.iconv_name(encoding) || "UTF-16"
        if iconv == "UTF-16LE"
          {"utf-16-le", "le", 0}
        elsif iconv == "UTF-16BE"
          {"utf-16-be", "be", 0}
        elsif bytes.size >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe
          {"utf-16-le", "le", 2}
        elsif bytes.size >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff
          {"utf-16-be", "be", 2}
        else
          {"utf-16-le", "le", 0}
        end
      end

      private def self.utf16_decode_error(bytes : Bytes, encoding : String) : String?
        name, endian, offset = utf16_codec_info(bytes, encoding)
        i = offset
        while i < bytes.size
          if i + 1 >= bytes.size
            return "'#{name}' codec can't decode byte 0x#{bytes[i].to_s(16, precision: 2)} in position #{i}: truncated data"
          end
          unit = endian == "le" ? (bytes[i].to_i | (bytes[i + 1].to_i << 8)) : ((bytes[i].to_i << 8) | bytes[i + 1].to_i)
          if unit >= 0xD800 && unit <= 0xDBFF
            if i + 3 >= bytes.size
              return "'#{name}' codec can't decode bytes in position #{i}-#{i + 1}: unexpected end of data"
            end
            low = endian == "le" ? (bytes[i + 2].to_i | (bytes[i + 3].to_i << 8)) : ((bytes[i + 2].to_i << 8) | bytes[i + 3].to_i)
            unless low >= 0xDC00 && low <= 0xDFFF
              return "'#{name}' codec can't decode bytes in position #{i}-#{i + 1}: illegal UTF-16 surrogate"
            end
            i += 4
          elsif unit >= 0xDC00 && unit <= 0xDFFF
            return "'#{name}' codec can't decode bytes in position #{i}-#{i + 1}: illegal encoding"
          else
            i += 2
          end
        end
        nil
      end

      private def self.utf32_codec_info(bytes : Bytes, encoding : String) : {String, String, Int32} # ameba:disable Metrics/CyclomaticComplexity
        iconv = PythonCodecs.iconv_name(encoding) || "UTF-32"
        if iconv == "UTF-32LE"
          {"utf-32-le", "le", 0}
        elsif iconv == "UTF-32BE"
          {"utf-32-be", "be", 0}
        elsif bytes.size >= 4 && bytes[0] == 0xff && bytes[1] == 0xfe && bytes[2] == 0 && bytes[3] == 0
          {"utf-32-le", "le", 4}
        elsif bytes.size >= 4 && bytes[0] == 0 && bytes[1] == 0 && bytes[2] == 0xfe && bytes[3] == 0xff
          {"utf-32-be", "be", 4}
        else
          {"utf-32-le", "le", 0}
        end
      end

      private def self.utf32_decode_error(bytes : Bytes, encoding : String) : String?
        name, endian, offset = utf32_codec_info(bytes, encoding)
        i = offset
        while i < bytes.size
          if i + 3 >= bytes.size
            return "'#{name}' codec can't decode bytes in position #{i}-#{bytes.size - 1}: truncated data"
          end
          value = if endian == "le"
                    bytes[i].to_u32 | (bytes[i + 1].to_u32 << 8) | (bytes[i + 2].to_u32 << 16) | (bytes[i + 3].to_u32 << 24)
                  else
                    (bytes[i].to_u32 << 24) | (bytes[i + 1].to_u32 << 16) | (bytes[i + 2].to_u32 << 8) | bytes[i + 3].to_u32
                  end
          if value > 0x10FFFF
            return "'#{name}' codec can't decode bytes in position #{i}-#{i + 3}: code point not in range(0x110000)"
          end
          if value >= 0xD800 && value <= 0xDFFF
            return "'#{name}' codec can't decode bytes in position #{i}-#{i + 3}: code point in surrogate code point range(0xd800, 0xe000)"
          end
          i += 4
        end
        nil
      end

      # CPython's "'utf-8' codec can't decode byte 0xNN in position N: reason".
      private def self.utf8_decode_error(bytes : Bytes) : String
        position, reason = utf8_failure(bytes)
        "'utf-8' codec can't decode byte 0x#{bytes[position].to_s(16, precision: 2)} in position #{position}: #{reason}"
      end

      # iconv refuses the content: report the first byte that cannot be
      # decoded under this codec, in CPython's wording (its own
      # UnicodeDecodeError names the same byte and offset).
      private def self.codec_decode_error(encoding : String, bytes : Bytes) : String
        position = first_undecodable(bytes, encoding)
        if PythonCodecs.charmap?(encoding)
          return "'charmap' codec can't decode byte 0x#{bytes[position].to_s(16, precision: 2)} in position #{position}: character maps to <undefined>"
        end
        name = PythonCodecs.error_codec_name(encoding)
        "'#{name}' codec can't decode byte 0x#{bytes[position].to_s(16, precision: 2)} in position #{position}: invalid start byte"
      end

      # Character-wise encode failure (a character the target codec cannot
      # represent), reported the way CPython's UnicodeEncodeError is.
      private def self.codec_encode_error(encoding : String, text : String) : String
        position = first_unencodable(text, encoding)
        char = text[position]
        if PythonCodecs.charmap?(encoding)
          return "'charmap' codec can't encode character '#{python_char_escape(char)}' in position #{position}: character maps to <undefined>"
        end
        name = PythonCodecs.error_codec_name(encoding)
        reason = name == "ascii" ? "ordinal not in range(128)" : "ordinal not in range(256)"
        "'#{name}' codec can't encode character '#{python_char_escape(char)}' in position #{position}: #{reason}"
      end

      private def self.python_char_escape(char : Char) : String
        ord = char.ord
        if ord < 0x100
          "\\x#{ord.to_s(16, precision: 2)}"
        elsif ord < 0x10000
          "\\u#{ord.to_s(16, precision: 4)}"
        else
          "\\U#{ord.to_s(16, precision: 8)}"
        end
      end

      # Byte offset of the first byte that does not decode on its own under
      # `encoding`, found by converting each leading prefix with iconv.
      private def self.first_undecodable(bytes : Bytes, encoding : String) : Int32
        iconv = PythonCodecs.iconv_name(encoding) || "utf-8"
        index = 0
        while index < bytes.size
          unless iconv_decodes?(bytes[0, index + 1], iconv)
            return index
          end
          index += 1
        end
        0
      end

      # Character offset of the first character `encoding` cannot encode.
      private def self.first_unencodable(text : String, encoding : String) : Int32
        iconv = PythonCodecs.iconv_name(encoding) || "utf-8"
        index = 0
        while index < text.size
          unless iconv_encodes?(text[0, index + 1], iconv)
            return index
          end
          index += 1
        end
        0
      end

      private def self.iconv_decodes?(bytes : Bytes, iconv : String) : Bool
        Process.run("iconv", ["-f", iconv, "-t", "UTF-8"],
          input: IO::Memory.new(bytes), output: Process::Redirect::Close, error: Process::Redirect::Close).success?
      end

      private def self.iconv_encodes?(text : String, iconv : String) : Bool
        Process.run("iconv", ["-f", "UTF-8", "-t", iconv],
          input: IO::Memory.new(text), output: Process::Redirect::Close, error: Process::Redirect::Close).success?
      end

      # First ill-formed position plus CPython's reason string for it.
      private def self.utf8_failure(bytes : Bytes) : {Int32, String} # ameba:disable Metrics/CyclomaticComplexity
        index = 0
        while index < bytes.size
          byte = bytes[index]
          if byte < 0x80
            index += 1
            next
          end
          if byte < 0xC2 || byte > 0xF4
            return {index, "invalid start byte"}
          end
          needed, first_low, first_high = if byte < 0xE0
                                            {1, 0x80, 0xBF}
                                          elsif byte < 0xF0
                                            {2, byte == 0xE0 ? 0xA0 : 0x80, 0xBF}
                                          else
                                            {3, byte == 0xF0 ? 0x90 : 0x80, byte == 0xF4 ? 0x8F : 0xBF}
                                          end
          (1..needed).each do |offset|
            return {index, "unexpected end of data"} if index + offset >= bytes.size
            continuation = bytes[index + offset]
            low = offset == 1 ? first_low : 0x80
            high = offset == 1 ? first_high : 0xBF
            # CPython blames the SEQUENCE'S START byte here, not the bad
            # continuation: b'caf\xe9 '.decode() says "can't decode byte
            # 0xe9 in position 3: invalid continuation byte" and never
            # names the 0x20 that broke it. Verified against CPython 3.13
            # for a 2-, 3- and 4-byte lead, an overlong and a surrogate
            # encoding (issue #2647).
            return {index, "invalid continuation byte"} unless continuation.in?(low..high)
          end
          index += needed + 1
        end
        {0, "invalid start byte"}
      end
    end
  end
end
