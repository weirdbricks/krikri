require "../minitest_helper"
require "../../src/krikri/ansible_splitter"
require "../../src/krikri/lookup_plugins"

# Expected values were read from ansible-core 2.21.6's own functions
# (ansible.parsing.Krikri::AnsibleSplitter.split_args / parse_kv, ansible.parsing.quoting
# .unquote) run directly, not from this port's output (issue #3517).
describe "Krikri::AnsibleSplitter" do
  it "keeps an escaped single quote inside a token instead of opening a quote" do
    Krikri::AnsibleSplitter.split_args("a=it\\'s b=2").must_equal(["a=it\\'s", "b=2"])
    Krikri::AnsibleSplitter.parse_kv("a=it\\'s b=2").must_equal({"a" => "it's", "b" => "2"})
  end

  it "keeps an escaped double quote inside a quoted value" do
    Krikri::AnsibleSplitter.split_args(%(a="x \\"y\\" z" b=2)).must_equal([%(a="x \\"y\\" z"), "b=2"])
    Krikri::AnsibleSplitter.parse_kv(%(a="x \\"y\\" z" b=2)).must_equal({"a" => %(x "y" z), "b" => "2"})
  end

  it "keeps an escaped equals sign in the value and makes an all-escaped token raw" do
    Krikri::AnsibleSplitter.parse_kv("a=b\\=c d=e").must_equal({"a" => "b\\=c", "d" => "e"})
    Krikri::AnsibleSplitter.parse_kv("\\=x y=1").must_equal({"y" => "1", "_raw_params" => "=x"})
    Krikri::AnsibleSplitter.parse_kv("a\\=b").must_equal({"_raw_params" => "a=b"})
  end

  it "keeps a trailing backslash in an unquoted value" do
    Krikri::AnsibleSplitter.parse_kv("k=v\\").must_equal({"k" => "v\\"})
  end

  it "keeps the spacing of raw parameters, including a double space" do
    Krikri::AnsibleSplitter.split_args("raw  double  space").must_equal(["raw ", "double ", "space"])
    Krikri::AnsibleSplitter.parse_kv("raw  double  space").must_equal({"_raw_params" => "raw  double  space"})
    Krikri::AnsibleSplitter.parse_kv("pathx  with=2 more").must_equal({"with" => "2", "_raw_params" => "pathx  more"})
  end

  it "splits key=value pairs separated by several spaces" do
    Krikri::AnsibleSplitter.parse_kv("x=1  y=2").must_equal({"x" => "1", "y" => "2"})
  end

  it "keeps a quoted value with spaces whole and leaves the rest raw" do
    Krikri::AnsibleSplitter.parse_kv(%(name="a b" tail)).must_equal({"name" => "a b", "_raw_params" => "tail"})
  end

  it "keeps a jinja2 block with spaces inside one token" do
    Krikri::AnsibleSplitter.split_args(%(p="{{ a b }}" q=2)).must_equal([%(p="{{ a b }}"), "q=2"])
    Krikri::AnsibleSplitter.split_args("{{ a b }} c").must_equal(["{{ a b }}", "c"])
  end

  it "drops a bare line-continuation backslash outside quotes" do
    Krikri::AnsibleSplitter.split_args("a=b \\ c=d").must_equal(["a=b", "c=d"])
  end

  it "decodes escapes in key=value tokens, leaving an unknown escape as written" do
    Krikri::AnsibleSplitter.parse_kv("key=\\n\\t").must_equal({"key" => ""})
    Krikri::AnsibleSplitter.decode_escapes("a\\tb\\\\c\\q").must_equal("a\tb\\c\\q")
    Krikri::AnsibleSplitter.decode_escapes("\\x41\\u00e9\\U0001F600").must_equal("A\u00e9\u{1F600}")
    Krikri::AnsibleSplitter.decode_escapes("\\N{LATIN SMALL LETTER E WITH ACUTE}").must_equal("\u00e9")
    Krikri::AnsibleSplitter.decode_escapes("\\u12").must_equal("\\u12")
  end

  it "raises the splitter's own error for an unbalanced quote or jinja2 block" do
    ex = assert_raises(Krikri::AnsibleSplitter::ParserError) do
      Krikri::AnsibleSplitter.split_args(%(k="v\\"))
    end
    ex.message.to_s.must_equal(%(failed at splitting arguments, either an unbalanced jinja2 block or quotes: k="v\\"))
    assert_raises(Krikri::AnsibleSplitter::ParserError) { Krikri::AnsibleSplitter.parse_kv("k='v\\'") }
    assert_raises(Krikri::AnsibleSplitter::ParserError) { Krikri::AnsibleSplitter.parse_kv("x='8") }
  end

  it "joins raw tokens with one space, not after a newline" do
    Krikri::AnsibleSplitter.join_args(["a", "b"]).must_equal("a b")
    Krikri::AnsibleSplitter.join_args(["a\n", "b"]).must_equal("a\nb")
    Krikri::AnsibleSplitter.join_args([] of String).must_equal("")
  end

  it "unquotes only a matching pair whose closing quote is not escaped" do
    Krikri::AnsibleSplitter.unquote(%("a")).must_equal("a")
    Krikri::AnsibleSplitter.unquote("'a'").must_equal("a")
    Krikri::AnsibleSplitter.unquote(%("")).must_equal("")
    Krikri::AnsibleSplitter.unquote(%(")).must_equal(%("))
    Krikri::AnsibleSplitter.unquote(%("abc\\)).must_equal(%("abc\\))
    Krikri::AnsibleSplitter.unquote("'\\'").must_equal("'\\'")
    Krikri::AnsibleSplitter.unquote("'a\\'").must_equal("'a\\'")
    Krikri::AnsibleSplitter.unquote("'x\"").must_equal("'x\"")
    Krikri::AnsibleSplitter.unquote(%("a\\\\")).must_equal(%("a\\\\"))
  end
end

describe "lookup('sequence', ...) key=value parsing (issue #3517)" do
  it "fails the lookup with the splitter's message on an unbalanced quote" do
    ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
      Krikri::LookupPlugins.sequence_lookup("start=1 end=3 format='x")
    end
    ex.message.to_s.must_equal(
      "The lookup plugin 'sequence' failed: failed at splitting arguments, " \
      "either an unbalanced jinja2 block or quotes: start=1 end=3 format='x")
  end
end
