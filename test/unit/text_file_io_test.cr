require "../minitest_helper"
require "../../src/krikri/plugin_helpers/text_file_io"

# The failure texts are real ansible-core 2.21.6 runs: lineinfile on a file
# that does not decode raises CPython's UnicodeDecodeError, and its message
# is what the task's msg carries.
describe Krikri::PluginHelpers::TextFileIO do
  it "decodes valid UTF-8 unchanged" do
    Krikri::PluginHelpers::TextFileIO.decode("héllo\n".to_slice, "utf-8").must_equal({"héllo\n", nil})
  end

  it "reports an invalid start byte with CPython's wording" do
    _, error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x6f, 0x6b, 0x0a, 0xff], "utf-8")
    error.must_equal("'utf-8' codec can't decode byte 0xff in position 3: invalid start byte")
  end

  it "reports an invalid continuation byte at the sequence's start" do
    # CPython blames the SEQUENCE'S START byte, not the bad continuation:
    # bytes([0xc3, 0x28]).decode('utf-8') says "byte 0xc3 in position 0"
    # and never names the 0x28 that broke it (verified against CPython
    # 3.13; issue #2647).
    _, error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0xc3, 0x28], "utf-8")
    error.must_equal("'utf-8' codec can't decode byte 0xc3 in position 0: invalid continuation byte")
  end

  it "reports a truncated sequence as unexpected end of data at its start" do
    _, error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x61, 0xc3], "utf-8")
    error.must_equal("'utf-8' codec can't decode byte 0xc3 in position 1: unexpected end of data")
  end

  it "round-trips a single-byte encoding through iconv" do
    bytes, error = Krikri::PluginHelpers::TextFileIO.encode("naïve", "iso-8859-1")
    error.must_be_nil
    bytes.hexstring.must_equal("6e61ef7665")

    text, decode_error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x6e, 0x61, 0xef, 0x76, 0x65], "iso-8859-1")
    decode_error.must_be_nil
    text.must_equal("naïve")
  end

  it "fails an unknown codec name with Ansible's module-crash wording" do
    Krikri::PluginHelpers::TextFileIO.decode("x\n".to_slice, "20")
      .must_equal({"", "Task failed: Module failed: unknown encoding: 20"})
  end

  it "resolves Python's own codec spellings (latin-1)" do
    text, error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x63, 0x61, 0x66, 0xe9], "Latin-1")
    error.must_be_nil
    text.must_equal("café")
  end

  it "reports CPython's ASCII decode and encode errors" do
    _, decode_error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x63, 0x61, 0x66, 0xe9], "ascii")
    decode_error.must_equal("'ascii' codec can't decode byte 0xe9 in position 3: ordinal not in range(128)")

    _, encode_error = Krikri::PluginHelpers::TextFileIO.encode("aé", "ascii")
    encode_error.must_equal("'ascii' codec can't encode character '\\xe9' in position 1: ordinal not in range(128)")
  end

  it "strips a leading BOM for utf-8-sig and writes one on encode" do
    text, error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0xef, 0xbb, 0xbf, 0x66, 0x6f, 0x6f], "utf-8-sig")
    error.must_be_nil
    text.must_equal("foo")

    bytes, encode_error = Krikri::PluginHelpers::TextFileIO.encode("foo", "utf-8-sig")
    encode_error.must_be_nil
    bytes.must_equal(Bytes[0xef, 0xbb, 0xbf, 0x66, 0x6f, 0x6f])
  end

  it "reports CPython's truncated-data wording for UTF-16 and UTF-32" do
    _, utf16_error = Krikri::PluginHelpers::TextFileIO.decode("oddbytes\n".to_slice, "utf-16")
    utf16_error.must_equal("'utf-16-le' codec can't decode byte 0x0a in position 8: truncated data")

    _, utf16be_error = Krikri::PluginHelpers::TextFileIO.decode("abc".to_slice, "utf-16-be")
    utf16be_error.must_equal("'utf-16-be' codec can't decode byte 0x63 in position 2: truncated data")

    _, utf32_error = Krikri::PluginHelpers::TextFileIO.decode("abc".to_slice, "utf-32")
    utf32_error.must_equal("'utf-32-le' codec can't decode bytes in position 0-2: truncated data")
  end

  it "normalizes codec names like Python (padding and punctuation collapse)" do
    Krikri::PythonCodecs.known?(" latin-1 ").must_equal(true)
    Krikri::PythonCodecs.iconv_name(" latin-1 ").must_equal("iso8859-1")
    Krikri::PythonCodecs.known?("Latin 1").must_equal(true)
  end

  it "reports charmap codecs with CPython's charmap wording" do
    _, decode_error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x63, 0x61, 0x66, 0xe9, 0x81], "cp1252")
    decode_error.must_equal("'charmap' codec can't decode byte 0x81 in position 4: character maps to <undefined>")

    _, encode_error = Krikri::PluginHelpers::TextFileIO.encode("Ā", "cp1252")
    encode_error.must_equal("'charmap' codec can't encode character '\\u0100' in position 0: character maps to <undefined>")
  end

  it "reports CPython's UTF-16 surrogate and UTF-32 code point errors" do
    _, utf16_error = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0xff, 0xfe, 0x00, 0xd8], "utf-16")
    utf16_error.must_equal("'utf-16-le' codec can't decode bytes in position 2-3: unexpected end of data")

    _, utf16_surrogate = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x00, 0xd8, 0x41, 0x00], "utf-16")
    utf16_surrogate.must_equal("'utf-16-le' codec can't decode bytes in position 0-1: illegal UTF-16 surrogate")

    _, utf16_low = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x00, 0xdc], "utf-16")
    utf16_low.must_equal("'utf-16-le' codec can't decode bytes in position 0-1: illegal encoding")

    _, utf32_range = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0xff, 0xff, 0xff, 0xff], "utf-32-le")
    utf32_range.must_equal("'utf-32-le' codec can't decode bytes in position 0-3: code point not in range(0x110000)")

    _, utf32_surrogate = Krikri::PluginHelpers::TextFileIO.decode(Bytes[0x00, 0xd8, 0x00, 0x00], "utf-32-le")
    utf32_surrogate.must_equal("'utf-32-le' codec can't decode bytes in position 0-3: code point in surrogate code point range(0xd800, 0xe000)")
  end
end
