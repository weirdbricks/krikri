require "../minitest_helper"
require "../../src/krikri/lookups/file_parse_lookups"

private alias ConfigParser = Krikri::Lookups::ConfigParser
private alias Ini = Krikri::Lookups::FileParseLookups::Ini

private def parse_ini_config(content : String, *, allow_no_value = false, case_sensitive = false,
                             interpolation = true) : ConfigParser
  parser = ConfigParser.new(allow_no_value: allow_no_value,
    case_sensitive: case_sensitive, interpolation: interpolation)
  parser.read(content)
  parser
end

describe "configparser ini semantics" do
  it "lowercases option names, keeps section names and inherits DEFAULT" do
    parser = parse_ini_config("[DEFAULT]\nbase=1\n[s]\nKey=two\n")
    parser.get("s", "key").must_equal("two")
    parser.get("s", "BASE").must_equal("1")
    parser.items("s").must_equal([{"base", "1"}, {"key", "two"}])
    parser.get("DEFAULT", "base").must_equal("1")
  end

  it "keeps option case with case_sensitive and does not fold the lookup key" do
    parser = parse_ini_config("[s]\nMiXeD=yes\n", case_sensitive: true)
    parser.get("s", "MiXeD").must_equal("yes")
    assert_raises(ConfigParser::NoOptionError) { parser.get("s", "mixed") }
  end

  it "rejects a file without a section header and quotes the line" do
    ex = assert_raises(ConfigParser::MissingSectionHeaderError) { parse_ini_config("k1=one\n[s]\nk2=two\n") }
    ex.message.to_s.must_equal("File contains no section headers.\nfile: '<???>', line: 1\n'k1=one\\n'")
  end

  it "collects a bogus line into the parsing-errors message" do
    ex = assert_raises(ConfigParser::ParsingError) { parse_ini_config("[s]\nbare\n") }
    ex.message.to_s.must_equal("Source contains parsing errors: '<???>'\n\t[line  2]: 'bare\\n'")
  end

  it "accepts a valueless option only with allow_no_value" do
    ex = assert_raises(ConfigParser::ParsingError) { parse_ini_config("[s]\nbare\n") }
    ex.message.to_s.includes?("bare").must_equal(true)
    parser = parse_ini_config("[s]\nbare\nk=1\n", allow_no_value: true)
    parser.get("s", "bare").must_be_nil
    parser.get("s", "k").must_equal("1")
  end

  it "raises the duplicate messages real's configparser does" do
    dup_option = assert_raises(ConfigParser::DuplicateOptionError) { parse_ini_config("[s]\na=1\na=2\n") }
    dup_option.message.to_s.must_equal(
      "While reading from '<???>' [line  3]: option 'a' in section 's' already exists")
    dup_section = assert_raises(ConfigParser::DuplicateSectionError) { parse_ini_config("[s]\na=1\n[s]\nb=2\n") }
    dup_section.message.to_s.must_equal(
      "While reading from '<???>' [line  3]: section 's' already exists")
  end

  it "joins multiline values and keeps empty lines inside them" do
    parser = parse_ini_config("[s]\na = one\n  two\n\n  three\nb = 2\n")
    parser.get("s", "a").must_equal("one\ntwo\n\nthree")
  end

  it "interpolates %(name)s and escapes %%, failing a bare %" do
    parser = parse_ini_config("[s]\na=%(b)s/x\nb=1\nc=100%%\n")
    parser.get("s", "a").must_equal("1/x")
    parser.get("s", "c").must_equal("100%")
    ex = assert_raises(ConfigParser::InterpolationSyntaxError) do
      parse_ini_config("[s]\na=100%\n").get("s", "a")
    end
    ex.message.to_s.must_equal("'%' must be followed by '%' or '(', found: '%'")
  end

  it "fails an interpolation key that names no option" do
    ex = assert_raises(ConfigParser::InterpolationMissingOptionError) do
      parse_ini_config("[s]\na=%(nope)s\n").get("s", "a")
    end
    ex.message.to_s.must_equal(
      "Bad value substitution: option 'a' in section 's' contains an interpolation key " \
      "'nope' which is not a valid option name.")
  end
end

describe "shared ini lookup plugin" do
  it "reads every term, folds case, honours default and the properties type" do
    ini = PluginSpecHelper.tmp_path("shared_ini_test.ini")
    File.write(ini, "[s]\nk2=two\nnum=42\n")
    props = PluginSpecHelper.tmp_path("shared_ini_test.properties")
    File.write(props, "a=1\nb=two\n")
    resolve = ->(file : String) { file }

    Ini.run(["k2 section=s file=#{ini}"], {} of String => String?, &resolve).must_equal(["two"])
    Ini.run(["K2 section=s file=#{ini}"], {} of String => String?, &resolve).must_equal(["two"])
    Ini.run(["missing section=s file=#{ini} default=dflt"], {} of String => String?, &resolve).must_equal(["dflt"])
    Ini.run(["missing section=s file=#{ini}"], {} of String => String?, &resolve).must_equal([""])
    Ini.run(["k2 section=s file=#{ini}", "num section=s file=#{ini}"], {} of String => String?, &resolve).must_equal(["two", "42"])
    Ini.run(["a section=s file=#{props} type=properties"], {} of String => String?, &resolve).must_equal(["1"])
    File.delete(ini)
    File.delete(props)
  end

  it "matches a key as a regex and returns every value, DEFAULT keys first" do
    ini = PluginSpecHelper.tmp_path("shared_ini_regex.ini")
    File.write(ini, "[DEFAULT]\nd=1\n[s]\nk2=two\nnum=42\nMiXeD=yes\n")
    resolve = ->(file : String) { file }
    Ini.run([".* section=s file=#{ini} re=true"], {} of String => String?, &resolve).must_equal(["1", "two", "42", "yes"])
    Ini.run(["nope section=s file=#{ini} re=true"], {} of String => String?, &resolve).must_equal([] of String?)
    File.delete(ini)
  end

  it "fails a vanished section and a file without section headers" do
    ini = PluginSpecHelper.tmp_path("shared_ini_errors.ini")
    File.write(ini, "[s]\nk=1\n")
    bad = PluginSpecHelper.tmp_path("shared_ini_no_header.ini")
    File.write(bad, "k=1\n")
    resolve = ->(file : String) { file }

    ex = assert_raises(Krikri::Lookups::FileParseLookups::Error) do
      Ini.run(["k section=nope file=#{ini}"], {} of String => String?, &resolve)
    end
    ex.message.to_s.must_equal("No section 'nope' in '#{ini}'.")

    header = assert_raises(Krikri::Lookups::FileParseLookups::Error) do
      Ini.run(["k file=#{bad}"], {} of String => String?, &resolve)
    end
    header.message.to_s.must_equal("File contains no section headers.\nfile: '<???>', line: 1\n'k=1\\n'")
    File.delete(ini)
    File.delete(bad)
  end
end
