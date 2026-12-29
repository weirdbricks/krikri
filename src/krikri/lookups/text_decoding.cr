require "../plugin_helpers/python_codecs"
require "../surrogate_escape"
require "../task_executor/result_display"

module Krikri
  module Lookups
    # CPython's text decoding for the two controller-side file lookups.
    # `csvfile` and `ini` reach a codec through two different seams, and
    # the seams disagree on purpose (all live-verified against
    # ansible-core 2.21.6, issue #2819):
    #
    # - csvfile runs the plugin's own `open(file, encoding=...)`, a text
    #   stream whose INCREMENTAL decoder rejects a BOM-less utf-16/utf-32
    #   stream ("Stream does not start with BOM") and whose errors are
    #   strict, so one undecodable byte fails the task with CPython's
    #   UnicodeDecodeError text.
    # - ini runs DataLoader.get_text_file_contents, `bytes.decode()` over
    #   the whole file: utf-16 without a BOM falls back to the machine's
    #   native byte order instead of failing, and an undecodable file is
    #   re-decoded with errors='surrogateescape' plus a deprecation, so the
    #   escaped characters reach configparser instead of failing the task.
    #   The utf-16/utf-32 codecs refuse that retry too, so those errors
    #   still fail the lookup.
    #
    # Codec names resolve through CPython's registry (PythonCodecs carries
    # it), so a name Python does not have fails with LookupError's
    # "unknown encoding: <name>" in the spelling the user passed, never
    # silently as UTF-8.
    module TextDecoding
      # The lookup wrapper puts this message straight after "The lookup
      # plugin '<name>' failed: ", which is how both an unknown codec name
      # (LookupError) and a decode failure (UnicodeDecodeError) surface.
      class Error < Exception
      end

      # One CPython UnicodeDecodeError, worded as its str(). `structural`
      # marks the errors the escape-aware retry cannot survive either:
      # CPython's utf-16/utf-32 decoders raise before the error handler
      # gets a say, so an ini file decoded as utf-16 can still fail.
      class DecodeError < Error
        getter position : Int32
        getter length : Int32
        getter? structural : Bool

        def initialize(display : String, byte : UInt8, @position : Int32,
                       @length : Int32, reason : String, @structural : Bool = false)
          if @length == 1
            super("'#{display}' codec can't decode byte 0x" \
                  "#{byte.to_s(16, precision: 2)} in position #{@position}: #{reason}")
          else
            super("'#{display}' codec can't decode bytes in position " \
                  "#{@position}-#{@position + @length - 1}: #{reason}")
          end
        end
      end

      # codecs.lookup()'s canonical families whose decode path differs from
      # glibc iconv (the utf-16/utf-32 BOM rules above) or which need
      # CPython's own error spelling. Everything else resolves through
      # PythonCodecs' baked registry, keyed by the same normalization.
      CANONICAL_OF = {
        "utf_8"                 => "utf-8",
        "utf8"                  => "utf-8",
        "u8"                    => "utf-8",
        "utf"                   => "utf-8",
        "cp65001"               => "utf-8",
        "utf8_ucs2"             => "utf-8",
        "utf8_ucs4"             => "utf-8",
        "utf_8_sig"             => "utf-8-sig",
        "utf_16"                => "utf-16",
        "utf16"                 => "utf-16",
        "u16"                   => "utf-16",
        "utf_16_le"             => "utf-16-le",
        "utf_16le"              => "utf-16-le",
        "unicodelittleunmarked" => "utf-16-le",
        "utf_16_be"             => "utf-16-be",
        "utf_16be"              => "utf-16-be",
        "unicodebigunmarked"    => "utf-16-be",
        "utf_32"                => "utf-32",
        "utf32"                 => "utf-32",
        "u32"                   => "utf-32",
        "utf_32_le"             => "utf-32-le",
        "utf_32le"              => "utf-32-le",
        "utf_32_be"             => "utf-32-be",
        "utf_32be"              => "utf-32-be",
        "ascii"                 => "ascii",
        "646"                   => "ascii",
        "ansi_x3_4_1968"        => "ascii",
        "ansi_x3_4_1986"        => "ascii",
        "cp367"                 => "ascii",
        "csascii"               => "ascii",
        "ibm367"                => "ascii",
        "iso646_us"             => "ascii",
        "iso_646_irv_1991"      => "ascii",
        "iso_ir_6"              => "ascii",
        "us"                    => "ascii",
        "us_ascii"              => "ascii",
        "iso8859_1"             => "iso8859-1",
        "iso_8859_1"            => "iso8859-1",
        "iso_8859_1_1987"       => "iso8859-1",
        "iso8859"               => "iso8859-1",
        "l1"                    => "iso8859-1",
        "latin"                 => "iso8859-1",
        "latin1"                => "iso8859-1",
        "latin_1"               => "iso8859-1",
        "8859"                  => "iso8859-1",
        "cp819"                 => "iso8859-1",
        "ibm819"                => "iso8859-1",
        "csisolatin1"           => "iso8859-1",
        "iso_ir_100"            => "iso8859-1",
      }

      # CPython's spelling of a codec in its decoder's error message, for
      # the multibyte families PythonCodecs carries under an iconv name.
      DISPLAY_OF = {
        "euc-jp"     => "euc_jp",
        "eucjp"      => "euc_jp",
        "euc-kr"     => "euc_kr",
        "euckr"      => "euc_kr",
        "iso2022jp"  => "iso2022_jp",
        "iso2022jp2" => "iso2022_jp_2",
        "iso2022kr"  => "iso2022_kr",
        "shift-jis"  => "shift_jis",
        "shift_jis"  => "shift_jis",
        "cp932"      => "cp932",
        "cp936"      => "gbk",
        "cp949"      => "cp949",
        "cp950"      => "cp950",
        "big5"       => "big5",
        "big5hkscs"  => "big5hkscs",
        "gb2312"     => "gb2312",
        "gbk"        => "gbk",
        "gb18030"    => "gb18030",
        "johab"      => "johab",
        "utf-7"      => "utf7",
      }

      # The cp codecs CPython decodes with a multibyte table; every other
      # single-byte codec goes through the shared charmap decoder, whose
      # error text names the codec "charmap" and its failure "character
      # maps to <undefined>" (cp874 and the cp125x line are the ones with
      # undefined bytes; the rest can never fail on any byte).
      MULTIBYTE_CP_CODECS = {"cp932", "cp936", "cp949", "cp950"}

      # csvfile's `open(file, encoding=...)`: incremental decoder, strict
      # errors.
      def self.decode_open_text(bytes : Bytes, encoding : String) : String
        decode(bytes, encoding, incremental: true, escape_undecodable: false, file_name: "")
      end

      # DataLoader.get_text_file_contents: bytes.decode(), then
      # errors='surrogateescape' with a deprecation when the strict pass
      # fails. A nil *encoding* is the loader's unspecified default; its
      # deprecation help_text then says the file must be UTF-8 encoded.
      def self.decode_loader_text(bytes : Bytes, encoding : String?, file_name : String) : String
        decode(bytes, encoding, incremental: false, escape_undecodable: true, file_name: file_name)
      end

      private def self.decode(bytes : Bytes, encoding : String?, incremental : Bool,
                              escape_undecodable : Bool, file_name : String) : String
        resolved_encoding = encoding || "utf-8"
        canonical = canonical_name(resolved_encoding)
        raise Error.new("unknown encoding: #{resolved_encoding}") unless canonical

        begin
          decode_strict(bytes, canonical, incremental)
        rescue ex : DecodeError
          # The retry only ever rescues CPython's byte-level errors; the
          # utf-16/utf-32 decoders raise structurally and fail either way.
          raise ex unless escape_undecodable && !ex.structural?
          text = decode_escaped(bytes, canonical)
          deprecate_decode_failure(file_name, resolved_encoding, encoding.nil?)
          text
        end
      end

      # The deprecation DataLoader emits after its surrogateescape retry
      # (Display.deprecated with version and help_text, hence the trailing
      # sentences). The same file and codec twice in a run prints once, as
      # Display deduplicates the formatted message.
      private def self.deprecate_decode_failure(file_name : String, encoding : String, unspecified : Bool) : Nil
        help_text = unspecified ? "This file must be UTF-8 encoded." : "Ensure the correct encoding was specified."
        ResultDisplay.emit_core_deprecation(
          "File '#{file_name}' could not be decoded as '#{encoding}'. " \
          "Invalid content has been escaped. This feature will be removed from " \
          "ansible-core version 2.23. #{help_text}")
      end

      # encodings.normalize_encoding: lower-case, every maximal run of
      # non-alphanumeric ('.' excepted) folded to one '_', leading and
      # trailing '_' dropped.
      private def self.normalize(encoding : String) : String
        String.build do |io|
          pending = false
          written = false
          encoding.each_char do |char|
            if char.ascii_alphanumeric? || char == '.'
              io << '_' if pending && written
              io << char.downcase
              pending = false
              written = true
            else
              pending = true
            end
          end
        end
      end

      # The canonical name, or nil when CPython has no codec under it.
      # UNTRANSLATABLE names (unicode-escape, punycode, ...) resolve but
      # have no iconv spelling; they keep decoding as raw bytes, which is
      # what krikri always did for a name outside utf-8/latin-1.
      private def self.canonical_name(encoding : String) : String?
        key = normalize(encoding)
        return nil if key.empty?
        return CANONICAL_OF[key] if CANONICAL_OF.has_key?(key)
        return PythonCodecs::ICONV_NAMES[key] if PythonCodecs::ICONV_NAMES.has_key?(key)
        return key if PythonCodecs::UNTRANSLATABLE.includes?(key)
        nil
      end

      private def self.decode_strict(bytes : Bytes, canonical : String, incremental : Bool) : String
        case canonical
        when "utf-8"     then decode_utf8(bytes, "utf-8")
        when "utf-8-sig" then decode_utf8_sig(bytes)
        when "ascii"     then decode_ascii(bytes)
        when "iso8859-1" then decode_latin1(bytes)
        when "cp1252"    then decode_cp1252(bytes)
        else                  decode_utf_family_or_iconv(bytes, canonical, incremental)
        end
      end

      private def self.decode_utf_family_or_iconv(bytes : Bytes, canonical : String,
                                                  incremental : Bool) : String
        case canonical
        when "utf-16"    then decode_bom_codec(bytes, "utf-16", "UTF-16", 2, incremental)
        when "utf-16-le" then decode_byte_order_codec(bytes, "utf-16-le", "UTF-16LE")
        when "utf-16-be" then decode_byte_order_codec(bytes, "utf-16-be", "UTF-16BE")
        when "utf-32"    then decode_bom_codec(bytes, "utf-32", "UTF-32", 4, incremental)
        when "utf-32-le" then decode_byte_order_codec(bytes, "utf-32-le", "UTF-32LE")
        when "utf-32-be" then decode_byte_order_codec(bytes, "utf-32-be", "UTF-32BE")
        else
          return String.new(bytes) if PythonCodecs::UNTRANSLATABLE.includes?(canonical)
          iconv_decode(bytes, canonical)
        end
      end

      private def self.decode_utf8(bytes : Bytes, display : String) : String
        index = 0
        while index < bytes.size
          if length = SurrogateEscape.valid_sequence_length(bytes, index)
            index += length
            next
          end
          raise DecodeError.new(display, bytes[index], index, 1, utf8_failure_reason(bytes, index))
        end
        String.new(bytes)
      end

      # CPython's three utf-8 reasons: a lead byte that can never start a
      # sequence, a sequence cut off by the end of the file, and a lead
      # byte whose continuation bytes are wrong.
      private def self.utf8_failure_reason(bytes : Bytes, index : Int32) : String
        length = utf8_lead_length(bytes[index])
        return "invalid start byte" if length.nil?
        return "unexpected end of data" if index + length > bytes.size
        "invalid continuation byte"
      end

      # The same lead-byte table SurrogateEscape validates against,
      # repeated because that one is private to the module.
      private def self.utf8_lead_length(lead : UInt8) : Int32?
        if lead <= 0x7F
          1
        elsif lead >= 0xC2 && lead <= 0xDF
          2
        elsif lead >= 0xE0 && lead <= 0xEF
          3
        elsif lead >= 0xF0 && lead <= 0xF4
          4
        end
      end

      private def self.decode_utf8_sig(bytes : Bytes) : String
        if bytes.size >= 3 && bytes[0] == 0xEF_u8 && bytes[1] == 0xBB_u8 && bytes[2] == 0xBF_u8
          decode_utf8(bytes[3, bytes.size - 3], "utf-8-sig")
        else
          decode_utf8(bytes, "utf-8-sig")
        end
      end

      private def self.decode_ascii(bytes : Bytes) : String
        bytes.each_with_index do |byte, index|
          raise DecodeError.new("ascii", byte, index, 1, "ordinal not in range(128)") if byte >= 0x80
        end
        String.new(bytes)
      end

      private def self.decode_latin1(bytes : Bytes) : String
        String.build do |io|
          bytes.each { |byte| io << byte.unsafe_chr }
        end
      end

      # CPython's cp1252 table leaves five bytes undefined and its charmap
      # decoder raises on them; glibc maps them to C1 controls instead, so
      # the check has to happen before iconv ever sees the bytes.
      CP1252_UNDEFINED = {0x81_u8, 0x8D_u8, 0x8F_u8, 0x90_u8, 0x9D_u8}

      private def self.decode_cp1252(bytes : Bytes) : String
        bytes.each_with_index do |byte, index|
          if CP1252_UNDEFINED.includes?(byte)
            raise DecodeError.new("charmap", byte, index, 1, "character maps to <undefined>")
          end
        end
        iconv_decode(bytes, "cp1252")
      end

      # utf-16/utf-32 without an explicit byte order: the BOM decides, and
      # a stream without one differs by seam (see the module comment).
      private def self.decode_bom_codec(bytes : Bytes, display : String, iconv_name : String,
                                        width : Int32, incremental : Bool) : String
        return "" if bytes.empty?
        if bytes.size < width
          # The incremental decoder reports the truncated tail before it
          # ever looks for a BOM, in the machine's own byte order.
          order = native_little_endian? ? "#{display}-le" : "#{display}-be"
          raise DecodeError.new(order, bytes[0], 0, bytes.size, "truncated data", structural: true)
        end

        if bom_present?(bytes, width)
          iconv_decode(bytes, iconv_name, display, structural: true)
        elsif incremental
          raise DecodeError.new(display, bytes[0], 0, width, "Stream does not start with BOM",
            structural: true)
        else
          buffer = IO::Memory.new(width + bytes.size)
          buffer.write(native_bom(width))
          buffer.write(bytes)
          iconv_decode(buffer.to_slice, iconv_name, display, structural: true)
        end
      end

      private def self.decode_byte_order_codec(bytes : Bytes, display : String, iconv_name : String) : String
        iconv_decode(bytes, iconv_name, display, structural: true)
      end

      private def self.bom_present?(bytes : Bytes, width : Int32) : Bool
        if width == 2
          (bytes[0] == 0xFF_u8 && bytes[1] == 0xFE_u8) || (bytes[0] == 0xFE_u8 && bytes[1] == 0xFF_u8)
        else
          (bytes[0] == 0xFF_u8 && bytes[1] == 0xFE_u8 && bytes[2] == 0x00_u8 && bytes[3] == 0x00_u8) ||
            (bytes[0] == 0x00_u8 && bytes[1] == 0x00_u8 && bytes[2] == 0xFE_u8 && bytes[3] == 0xFF_u8)
        end
      end

      private def self.native_little_endian? : Bool
        IO::ByteFormat::SystemEndian == IO::ByteFormat::LittleEndian
      end

      private def self.native_bom(width : Int32) : Bytes
        little = native_little_endian?
        if width == 2
          little ? Bytes[0xFF, 0xFE] : Bytes[0xFE, 0xFF]
        else
          little ? Bytes[0xFF, 0xFE, 0x00, 0x00] : Bytes[0x00, 0x00, 0xFE, 0xFF]
        end
      end

      # The surrogateescape retry. Each undecodable byte becomes the
      # private-use twin SurrogateEscape uses for CPython's U+DC80..U+DCFF
      # (the display layer turns it back into an escaped byte, and prints
      # "?" like ansible for one that reaches stdout).
      private def self.decode_escaped(bytes : Bytes, canonical : String) : String
        case canonical
        when "utf-8"
          SurrogateEscape.decode(bytes)
        when "utf-8-sig"
          if bytes.size >= 3 && bytes[0] == 0xEF_u8 && bytes[1] == 0xBB_u8 && bytes[2] == 0xBF_u8
            SurrogateEscape.decode(bytes[3, bytes.size - 3])
          else
            SurrogateEscape.decode(bytes)
          end
        when "ascii"
          String.build do |io|
            bytes.each { |byte| byte < 0x80 ? (io << byte.unsafe_chr) : (io << twin(byte)) }
          end
        when "iso8859-1"
          decode_latin1(bytes)
        else
          return String.new(bytes) if PythonCodecs::UNTRANSLATABLE.includes?(canonical)
          decode_escaped_via_strict(bytes, canonical)
        end
      end

      # A codec with no byte-level mapping of ours: decode as much as the
      # strict pass can, escape the byte it rejects, and resume after it
      # (CPython consumes one byte per error too). Resuming restarts the
      # codec, which loses a stateful codec's shift state across the
      # escaped byte - the price of not carrying CPython's per-codec
      # tables here.
      private def self.decode_escaped_via_strict(bytes : Bytes, canonical : String) : String
        output = IO::Memory.new
        offset = 0
        while offset < bytes.size
          chunk = bytes[offset, bytes.size - offset]
          begin
            output << decode_strict(chunk, canonical, incremental: false)
            break
          rescue ex : DecodeError
            position = ex.position.clamp(0, chunk.size)
            if position > 0
              output << decode_strict(chunk[0, position], canonical, incremental: false)
            end
            break if position >= chunk.size
            output << twin(chunk[position])
            offset += position + 1
          end
        end
        output.to_s
      end

      private def self.twin(byte : UInt8) : Char
        (SurrogateEscape::TWIN_BASE + byte - 0x80).chr
      end

      # The display name and failure reason CPython's decoder would use;
      # `canonical` is either a Python-canonical name or an iconv spelling
      # from PythonCodecs, so both spellings are accepted.
      private def self.error_display(canonical : String) : String
        return "charmap" if charmap_codec?(canonical)
        DISPLAY_OF[canonical]? || canonical
      end

      private def self.charmap_codec?(canonical : String) : Bool
        return false if MULTIBYTE_CP_CODECS.includes?(canonical)
        canonical.matches?(/\A(cp[0-9]+|[0-9]+|iso8859-.*|koi8-.*|mac-.*|tis-620|hp-roman8)\z/)
      end

      # glibc iconv, which carries most of CPython's single-byte and CJK
      # codecs. A missing iconv binary keeps the bytes as they came rather
      # than failing the lookup, as krikri always read them. `structural`
      # is what makes a utf-16/utf-32 failure refuse the surrogateescape
      # retry, like CPython's own decoders do.
      private def self.iconv_decode(bytes : Bytes, iconv_name : String,
                                    display : String? = nil,
                                    structural : Bool = false) : String
        input = IO::Memory.new(bytes)
        output = IO::Memory.new
        error = IO::Memory.new
        status = begin
          Process.run("iconv", ["-f", iconv_name, "-t", "UTF-8"],
            input: input, output: output, error: error)
        rescue File::Error
          return String.new(bytes)
        end
        return output.to_s if status.success?

        start, length, reason = iconv_failure(error.to_s, bytes, iconv_name)
        name = error_display(display || iconv_name)
        raise DecodeError.new(name, bytes[start]? || 0_u8, start, length, reason,
          structural: structural)
      end

      # glibc names the offset for a bad sequence; a stream that just stops
      # mid-sequence has no offset ("incomplete ... at end of buffer"), so
      # the trailing code unit is the culprit. CPython's own wording for a
      # utf-16/utf-32 failure is a surrogate/code-point verdict covering
      # the whole unit, or `truncated data` for a short tail.
      private def self.iconv_failure(message : String, bytes : Bytes,
                                     iconv_name : String) : {Int32, Int32, String}
        if match = message.match(/at position (\d+)/)
          if utf16_name?(iconv_name)
            {match[1].to_i, 2, "illegal UTF-16 surrogate"}
          elsif utf32_name?(iconv_name)
            {match[1].to_i, 4, "code point not in range(0x110000)"}
          else
            {match[1].to_i, 1, "illegal multibyte sequence"}
          end
        else
          width = utf32_name?(iconv_name) ? 4 : (utf16_name?(iconv_name) ? 2 : 1)
          start = bytes.size - (bytes.size % width)
          length = bytes.size - start
          length = 1 if length < 1
          {start, length, width > 1 ? "truncated data" : "incomplete multibyte sequence"}
        end
      end

      private def self.utf16_name?(iconv_name : String) : Bool
        iconv_name.upcase.starts_with?("UTF-16")
      end

      private def self.utf32_name?(iconv_name : String) : Bool
        iconv_name.upcase.starts_with?("UTF-32")
      end
    end
  end
end
