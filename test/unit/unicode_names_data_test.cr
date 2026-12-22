require "../minitest_helper"
require "../../src/krikri/unicode_names_data"
require "../../src/krikri/plugin_helpers/python_pattern"

private alias UnicodeNames = Krikri::UnicodeNames
private alias PythonPattern = Krikri::PythonPattern

describe UnicodeNames do
  it "answers the names unicodedata.lookup does, case-insensitively for table names" do
    UnicodeNames.lookup("EM DASH").must_equal(0x2014)
    UnicodeNames.lookup("em dash").must_equal(0x2014)
    UnicodeNames.lookup("Em Dash").must_equal(0x2014)
    UnicodeNames.lookup("LATIN SMALL LETTER A").must_equal(0x61)
    UnicodeNames.lookup("NULL").must_equal(0x0)
    UnicodeNames.lookup("YI SYLLABLE IT").must_equal(0xA000)
  end

  it "accepts the formal aliases lookup resolves" do
    UnicodeNames.lookup("LF").must_equal(0x0A)
    UnicodeNames.lookup("lf").must_equal(0x0A)
    UnicodeNames.lookup("BOM").must_equal(0xFEFF)
    UnicodeNames.lookup("ZWNBSP").must_equal(0xFEFF)
  end

  it "mirrors lookup's case rules for the algorithmic names" do
    # Hangul syllables are answered from the algorithm and only verbatim;
    # CJK ideographs take uppercase hex digits but tolerate leading zeros.
    UnicodeNames.lookup("HANGUL SYLLABLE GA").must_equal(0xAC00)
    UnicodeNames.lookup("hangul syllable ga").must_be_nil
    UnicodeNames.lookup("Hangul Syllable Ga").must_be_nil
    UnicodeNames.lookup("CJK UNIFIED IDEOGRAPH-4E00").must_equal(0x4E00)
    UnicodeNames.lookup("CJK UNIFIED IDEOGRAPH-04E00").must_equal(0x4E00)
    UnicodeNames.lookup("CJK UNIFIED IDEOGRAPH-4e00").must_be_nil
    UnicodeNames.lookup("CJK UNIFIED IDEOGRAPH-2A6E0").must_be_nil
  end

  it "returns nil for a name lookup does not know, named sequences included" do
    UnicodeNames.lookup("NOPE").must_be_nil
    UnicodeNames.lookup("KEYCAP NUMBER SIGN").must_be_nil
    UnicodeNames.lookup("").must_be_nil
  end
end

describe PythonPattern do
  describe "\\N{NAME}" do
    it "rewrites a resolved name to PCRE2's \\x{...}, inside a class too" do
      PythonPattern.python_error("a\\N{HYPHEN-MINUS}b").must_be_nil
      PythonPattern.scan("a\\N{HYPHEN-MINUS}b").translated.must_equal("a\\x{2d}b")
      PythonPattern.scan("[\\N{EM DASH}]").translated.must_equal("[\\x{2014}]")
      PythonPattern.scan("\\N{CJK UNIFIED IDEOGRAPH-4E00}+").translated.must_equal("\\x{4e00}+")
    end

    it "words the three failures the way re does, positions included" do
      PythonPattern.python_error("x\\N{BOGUS}y").must_equal("undefined character name 'BOGUS' at position 1")
      PythonPattern.python_error("xx\\Nyy").must_equal("missing { at position 4")
      PythonPattern.python_error("xx\\N{}yy").must_equal("missing character name at position 5")
      PythonPattern.python_error("xx\\N{EM DASH").must_equal("missing }, unterminated name at position 5")
      # A name lookup rejects is the same message as an unknown one.
      PythonPattern.python_error("\\N{hangul syllable ga}").must_equal(
        "undefined character name 'hangul syllable ga' at position 0")
    end
  end
end
