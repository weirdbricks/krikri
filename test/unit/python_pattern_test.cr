require "../minitest_helper"
require "../../src/krikri/plugin_helpers/python_pattern"

private alias PythonPattern = Krikri::PythonPattern

describe PythonPattern do
  describe ".python_error" do
    it "returns nil for a pattern both Python and PCRE2 accept" do
      PythonPattern.python_error("^port=").must_be_nil
      PythonPattern.python_error("^(en|ja|cn)$").must_be_nil
    end

    it "words an unterminated character class the way Python's re does (issue #869: an empty-list variable templated into a regexp yields `^[]`)" do
      PythonPattern.python_error("^[]").must_equal("unterminated character set at position 1")
      # Python points at the '[' itself, not the end of the pattern.
      PythonPattern.python_error("a[b").must_equal("unterminated character set at position 1")
    end

    it "words an unclosed group the way Python's re does" do
      PythonPattern.python_error("unmatched (").must_equal("missing ), unterminated subpattern at position 10")
    end

    it "rejects extensions Python takes but PCRE2 would accept" do
      PythonPattern.python_error("(?<name>x)").must_equal("unknown extension ?<n at position 1")
    end

    it "rewrites \\uXXXX so the compiled pattern means the same thing to PCRE2" do
      PythonPattern.python_error("\\u0041").must_be_nil
    end

    it "refuses a backreference to a group defined inside the same look-behind, as Python's re does" do
      # PCRE2 compiles these and matches nothing, so krikri used to report
      # `ok` where real fails the task. Python 3.13's own messages, pos included.
      PythonPattern.python_error("(?<=(a)\\1)x").must_equal(
        "cannot refer to group defined in the same lookbehind subpattern at position 9")
      # A nested assertion keeps the outer floor.
      PythonPattern.python_error("(?<=(a)(?<=\\1))x").must_equal(
        "cannot refer to group defined in the same lookbehind subpattern at position 13")
      # Named backreferences and conditionals carry their own token end.
      PythonPattern.python_error("(?<=(?P<n>a)(?P=n))x").must_equal(
        "cannot refer to group defined in the same lookbehind subpattern at position 18")
      PythonPattern.python_error("(?<=(a)(?(1)x|y))z").must_equal(
        "cannot refer to group defined in the same lookbehind subpattern at position 12")
      # An open group wins over the look-behind rule, and a reference to a
      # group defined OUTSIDE the assertion stays valid.
      PythonPattern.python_error("(?<=(\\1))x").must_equal("cannot refer to an open group at position 5")
      PythonPattern.python_error("(?<=(?:a)\\1)x").must_equal("invalid group reference 1 at position 10")
      PythonPattern.python_error("(?<=(a))(b)\\1").must_be_nil
      PythonPattern.python_error("(a)(?<=\\1)x").must_be_nil
      PythonPattern.python_error("(?!(a)\\1)x").must_be_nil
    end
  end

  describe ".scan" do
    it "defuses PCRE2's top-level POSIX-class misread of '[::]' (issue #1173: zhan9san.jenkins's `regexp: '^\\s*listen       [::]:80;'`)" do
      # Python opens a plain class (members ':', ':') where PCRE2 refuses
      # the pattern outright; escaping the member char makes PCRE2 see the
      # same membership.
      scan = PythonPattern.scan("^\\s*listen       [::]:80;")
      scan.error.must_be_nil
      scan.translated.must_equal("^\\s*listen       [\\::]:80;")
      PythonPattern.python_error("^\\s*listen       [::]:80;").must_be_nil
    end

    it "defuses the same misread for the '.' and '=' leads Python also treats as literal classes" do
      PythonPattern.python_error("[.x.]").must_be_nil
      PythonPattern.python_error("[=x=]").must_be_nil
      PythonPattern.scan("[.x.]").translated.must_equal("[\\.x.]")
      PythonPattern.scan("[=x=]").translated.must_equal("[\\=x=]")
    end

    it "leaves class shapes both engines already agree on untouched" do
      # PCRE2's probe aborts at the first unescaped ']' - no misread, and
      # the two engines already parse these identically. A '[' inside an
      # open class is escaped instead: PCRE2 reads it as POSIX class
      # syntax while Python treats it as a literal member.
      {"[a:b]" => "[a:b]", "[.:]" => "[.:]", "[=:]" => "[=:]",
       "[:a]b:]" => "[:a]b:]", "[:a[b]:]" => "[:a\\[b]:]",
       "[:]" => "[:]", "[[:alpha:]]" => "[\\[:alpha:]]"}.each do |raw, translated|
        scan = PythonPattern.scan(raw)
        scan.error.must_be_nil
        scan.translated.must_equal(translated)
      end
    end

    it "maps a later PCRE2 error position back through the class rewrite" do
      # '[:x:])' compiles the class but stumbles on the stray ')'; the
      # reported position is the source ')' (5), not the translated one
      # (6, two chars later after the inserted backslash).
      PythonPattern.python_error("[:x:])").must_equal("unbalanced parenthesis at position 5")
    end

    it "maps PCRE2 error positions through every length-changing rewrite" do
      PythonPattern.python_error("(?u:abc))").must_equal("unbalanced parenthesis at position 8")
      PythonPattern.python_error("(?u)abc)").must_equal("unbalanced parenthesis at position 7")
      PythonPattern.python_error("(?mu)abc)").must_equal("unbalanced parenthesis at position 8")
      PythonPattern.python_error("\\101)").must_equal("unbalanced parenthesis at position 4")
      PythonPattern.python_error("\\u0041)").must_equal("unbalanced parenthesis at position 6")
      PythonPattern.python_error("[[:digit:]])").must_equal("unbalanced parenthesis at position 11")
      PythonPattern.python_error("[[]])").must_equal("unbalanced parenthesis at position 4")
    end
  end

  describe ".python_error (replace parity)" do
    it "maps Python's \\Z to PCRE2's absolute end anchor" do
      PythonPattern.scan("foo\\Z").translated.must_equal("foo\\z")
      PythonPattern.python_error("foo\\Z").must_be_nil
    end

    it "reports duplicate and malformed group names the way re does" do
      PythonPattern.python_error("(?P<x>a)(?P<x>b)").must_equal(
        "redefinition of group name 'x' as group 2; was group 1 at position 12")
      PythonPattern.python_error("(?P<>a)").must_equal("missing group name at position 4")
      PythonPattern.python_error("(?P<a.b>x)").must_equal("bad character in group name 'a.b' at position 4")
      PythonPattern.python_error("(?P<x a)").must_equal("missing >, unterminated name at position 4")
      PythonPattern.python_error("(?P<x>a(?P=x))").must_equal("cannot refer to an open group at position 11")
      PythonPattern.python_error("(?P=x)").must_equal("unknown group name 'x' at position 4")
    end

    it "handles the str-pattern inline flag rules and drops the no-op u flag" do
      scan = PythonPattern.scan("(?u)abc")
      scan.error.must_be_nil
      scan.translated.must_equal("abc")
      PythonPattern.scan("(?iu)abc").translated.must_equal("(?i)abc")
      PythonPattern.scan("(?u:abc)").translated.must_equal("(?:abc)")
      PythonPattern.python_error("a(?i)b").must_equal("global flags not at the start of the expression at position 1")
      PythonPattern.python_error("(?-u)abc").must_equal("bad inline flags: cannot turn off flags 'a', 'u' and 'L' at position 4")
      PythonPattern.python_error("(?L)abc").must_equal("bad inline flags: cannot use 'L' flag with a str pattern at position 3")
      PythonPattern.python_error("(?a)(?u)a").must_equal("ASCII and UNICODE flags are incompatible")
      PythonPattern.python_error("(?i-i:abc)").must_equal("bad inline flags: flag turned on and off at position 5")
      PythonPattern.python_error("(?#x)(?i)a").must_be_nil
      PythonPattern.python_error("(?u)(?#x)(?i)a").must_be_nil
    end

    it "escapes POSIX-looking class brackets and rejects bad class ranges" do
      scan = PythonPattern.scan("[[:digit:]]")
      scan.error.must_be_nil
      scan.translated.must_equal("[\\[:digit:]]")
      PythonPattern.python_error("[a-\\d]").must_equal("bad character range a-\\d at position 1")
      PythonPattern.python_error("[\\d-a]").must_equal("bad character range \\d-a at position 1")
      PythonPattern.python_error("[z-a]").must_equal("bad character range z-a at position 1")
    end

    it "validates numeric backreferences and octal escapes like Python" do
      PythonPattern.python_error("(a)\\8").must_equal("invalid group reference 8 at position 4")
      PythonPattern.python_error("\\1(a)").must_equal("invalid group reference 1 at position 1")
      PythonPattern.python_error("(a\\1)").must_equal("cannot refer to an open group at position 2")
      PythonPattern.python_error("(a)\\g<1>").must_equal("bad escape \\g at position 3")
      PythonPattern.python_error("\\400").must_equal("octal escape value \\400 outside of range 0-0o377 at position 0")
      PythonPattern.scan("\\101").translated.must_equal("\\x{41}")
    end
  end

  it "enforces Python's fixed-width look-behind rule where PCRE2 is more permissive" do
    PythonPattern.python_error("(?<=ab)c").must_be_nil
    PythonPattern.python_error("(?<=(a))b").must_be_nil
    PythonPattern.python_error("(?<=a{2})b").must_be_nil
    PythonPattern.python_error("(?<=a|b)c").must_be_nil
    PythonPattern.python_error("(?<=[ab]{2})c").must_be_nil
    PythonPattern.python_error("(?<=a{1,3})b").must_equal("look-behind requires fixed-width pattern")
    PythonPattern.python_error("(?<=a+)b").must_equal("look-behind requires fixed-width pattern")
    PythonPattern.python_error("(?<=a|bc)d").must_equal("look-behind requires fixed-width pattern")
    PythonPattern.python_error("(?<=a(?:bc|d))e").must_equal("look-behind requires fixed-width pattern")
    PythonPattern.python_error("(?<=(?>ab))c").must_be_nil
    PythonPattern.python_error("(?<=a(?>b))c").must_be_nil
  end

  describe "quantifier bounds (issue #3376)" do
    it "rejects bounds at or over MAXREPEAT the way re's parser does" do
      PythonPattern.python_error("a{4294967295}").must_equal("the repetition number is too large")
      PythonPattern.python_error("a{999999999999999999999}").must_equal("the repetition number is too large")
      PythonPattern.python_error("a{,4294967295}").must_equal("the repetition number is too large")
      PythonPattern.python_error("a{0,4294967295}").must_equal("the repetition number is too large")
      PythonPattern.python_error("a{4294967295,}").must_equal("the repetition number is too large")
      PythonPattern.scan("a{4294967295}").error.must_equal("the repetition number is too large")
    end

    it "expands Python-valid bounds over PCRE2's 65535 cap for simple atoms" do
      # CPython accepts every bound below MAXREPEAT; PCRE2 caps a literal
      # quantifier at 65535, so the translator splits the count into
      # chunks PCRE2 can compile.
      PythonPattern.scan("a{65536}").error.must_be_nil
      PythonPattern.scan("a{65536}").translated.must_equal("a{65535}a{1}")
      PythonPattern.python_error("a{65536}").must_be_nil
      PythonPattern.python_error("a{65536,65537}").must_be_nil
      PythonPattern.python_error("a{65536,65537}+").must_be_nil
      PythonPattern.python_error("a{65536,}").must_be_nil
      PythonPattern.python_error("a{,65536}").must_be_nil
      PythonPattern.python_error("a{65536}?").must_be_nil
      PythonPattern.python_error("a{65536}+").must_be_nil
      PythonPattern.python_error("[ab]{65536}").must_be_nil
      PythonPattern.python_error("\\d{65536}").must_be_nil
      # Past PCRE2's 16-bit link-size ceiling the old wording remains.
      PythonPattern.python_error("a{4294967294}").must_equal("the repetition number is too large")
    end

    it "matches the same repetition counts after expanding a high bound" do
      exact_translated = PythonPattern.scan("a{65536}").translated
      exact = Regex.new("\\A(?:#{exact_translated})\\z")
      exact.matches?("a" * 65536).must_equal(true)
      exact.matches?("a" * 65535).must_equal(false)
      exact.matches?("a" * 65537).must_equal(false)
      bounded_translated = PythonPattern.scan("a{65535,65536}").translated
      bounded = Regex.new("\\A(?:#{bounded_translated})\\z")
      bounded.matches?("a" * 65535).must_equal(true)
      bounded.matches?("a" * 65536).must_equal(true)
      bounded.matches?("a" * 65537).must_equal(false)
    end

    it "words a high bound after an unusable or already-repeated item at parse time" do
      PythonPattern.python_error("{65536}").must_equal("nothing to repeat at position 0")
      PythonPattern.python_error("^{65536}").must_equal("nothing to repeat at position 1")
      PythonPattern.python_error("a*{65536}").must_equal("multiple repeat at position 2")
      PythonPattern.python_error("a{65536}{2}").must_equal("multiple repeat at position 8")
      PythonPattern.python_error("a{65536}[z-a]").must_equal("bad character range z-a at position 9")
      PythonPattern.python_error("[z-a]a{65536}").must_equal("bad character range z-a at position 1")
      PythonPattern.python_error("[z-a]\\N{").must_equal("bad character range z-a at position 1")
    end

    it "keeps structural parse errors ahead of conditional references and look-behind widths" do
      PythonPattern.python_error("(?<=a+)(?(1)a|b)").must_equal("invalid group reference 1 at position 10")
      PythonPattern.python_error("(?<=a+)(?(1)a|b").must_equal("missing ), unterminated subpattern at position 7")
      PythonPattern.python_error(")(?(1)a|b)").must_equal("unbalanced parenthesis at position 0")
      PythonPattern.python_error("(?(1)a").must_equal("missing ), unterminated subpattern at position 0")
      PythonPattern.python_error("(?<=a+)[").must_equal("unterminated character set at position 7")
      PythonPattern.python_error("a)([z-a]").must_equal("unbalanced parenthesis at position 1")
      PythonPattern.python_error("a{,})").must_equal("unbalanced parenthesis at position 4")
    end

    it "treats {,n} as {0,n} outside and inside look-behinds, as re does" do
      PythonPattern.python_error("a{,5}").must_be_nil
      PythonPattern.python_error("a{,}").must_be_nil
      PythonPattern.scan("a{,}").translated.must_equal("a*")
      PythonPattern.scan("a{,}?").translated.must_equal("a*?")
      PythonPattern.scan("a{,}+").translated.must_equal("a*+")
      PythonPattern.python_error("(?<=a{,5})x").must_equal("look-behind requires fixed-width pattern")
      PythonPattern.python_error("(?<=a{,})x").must_equal("look-behind requires fixed-width pattern")
    end

    it "words a look-behind wider than MAXCODE the way re's compiler does" do
      PythonPattern.python_error("(?<=a{2147483648}a{2147483648})x").must_equal("looks too much behind")
      PythonPattern.python_error("(?<=a{4294967294})x").must_equal("the repetition number is too large")
      # Width exactly at the cap is fixed-width in Python; PCRE2 still
      # refuses the >65535 repeat, which surfaces as the too-large text.
      PythonPattern.scan("(?<=a{2147483647}a{2147483648})x").error.must_be_nil
    end

    it "does not crash on bounds past Int32 in a look-behind" do
      PythonPattern.python_error("(?<=a{3000000000})x").must_equal("the repetition number is too large")
    end

    it "words min>max at parse time, before look-behind width checks" do
      PythonPattern.python_error("a{2,1}").must_equal("min repeat greater than max repeat at position 2")
      PythonPattern.python_error("{2,1}").must_equal("min repeat greater than max repeat at position 1")
      PythonPattern.python_error("(?<=a{2,1})x").must_equal("min repeat greater than max repeat at position 6")
      PythonPattern.python_error("a{2,1}[z-a]").must_equal("min repeat greater than max repeat at position 2")
      # A class range BEFORE the quantifier is still the earlier parse error.
      PythonPattern.python_error("[z-a]a{2,1}").must_equal("bad character range z-a at position 1")
      PythonPattern.python_error("(?<=a{2,1}[z-a])").must_equal("min repeat greater than max repeat at position 6")
      PythonPattern.python_error("a{2,4294967295}").must_equal("the repetition number is too large")
    end

    it "points repeated-quantifier errors at the quantifier token start" do
      PythonPattern.python_error("{2}").must_equal("nothing to repeat at position 0")
      PythonPattern.python_error("{2,3}").must_equal("nothing to repeat at position 0")
      PythonPattern.python_error("a{2}{3}").must_equal("multiple repeat at position 4")
      PythonPattern.python_error("a{2}*").must_equal("multiple repeat at position 4")
      PythonPattern.python_error("a{2}??").must_equal("multiple repeat at position 5")
      PythonPattern.python_error("a**").must_equal("multiple repeat at position 2")
    end
  end

  describe "verbose-mode (?x) comments and whitespace (issue #3376)" do
    it "skips verbose comments and whitespace without letting their tokens affect the scan" do
      PythonPattern.python_error("(?x)a # ( \n b").must_be_nil
      PythonPattern.python_error("(?x)# [z-a]\na").must_be_nil
      PythonPattern.python_error("(?x)(?<=a b)c").must_be_nil
      PythonPattern.python_error("(?x)(?<=a #x\n b)c").must_be_nil
      PythonPattern.python_error("(?x)# ( unmatched\na").must_be_nil
      PythonPattern.python_error("(?x)# c\\\na)").must_be_nil
      PythonPattern.scan("(?x)a # ( \n b").translated.must_equal("ab")
      PythonPattern.scan("(?x)(?<=a #x\n b)c").translated.must_equal("(?<=ab)c")
    end

    it "keeps verbose whitespace literal inside classes and when x is turned off" do
      PythonPattern.python_error("(?x)[a b]").must_be_nil
      PythonPattern.python_error("(?x)[z-a] # x").must_equal("bad character range z-a at position 5")
      PythonPattern.python_error("(?x:a b)c)").must_equal("unbalanced parenthesis at position 9")
      PythonPattern.python_error("(?x)(?-x:a b)c)").must_equal("unbalanced parenthesis at position 14")
      PythonPattern.python_error("(?x)a\\ b)").must_equal("unbalanced parenthesis at position 8")
      # A scoped x opened outside verbose mode must not leak past its ')'.
      PythonPattern.scan("(?x:a) b").translated.must_equal("(?:a) b")
      PythonPattern.scan("(?x:a(b) c) d").translated.must_equal("(?:a(b)c) d")
    end

    it "treats whitespace inside a brace quantifier as Python's parser does" do
      PythonPattern.python_error("(?x)a{ 2}").must_be_nil
      PythonPattern.scan("(?x)a{ 2}").translated.must_equal("a\\{2}")
      PythonPattern.python_error("(?x)a{2, 3}").must_be_nil
    end

    it "maps error positions back through removed verbose spans, with Python's line/column suffix" do
      PythonPattern.python_error("(?x)a # comment\n)").must_equal(
        "unbalanced parenthesis at position 16 (line 2, column 1)")
      PythonPattern.python_error("(?x)a # comment\n(").must_equal(
        "missing ), unterminated subpattern at position 16 (line 2, column 1)")
      PythonPattern.python_error("(?x)# c\na{2,1}").must_equal(
        "min repeat greater than max repeat at position 10 (line 2, column 3)")
      PythonPattern.python_error("(?x)a # c\nb{2,1}").must_equal(
        "min repeat greater than max repeat at position 12 (line 2, column 3)")
      PythonPattern.python_error("a\n)").must_equal(
        "unbalanced parenthesis at position 2 (line 2, column 1)")
      PythonPattern.python_error("a\n[z-a]").must_equal(
        "bad character range z-a at position 3 (line 2, column 2)")
    end

    it "rejects a trailing backslash inside a verbose comment as re's tokenizer does" do
      PythonPattern.python_error("(?x)# \\").must_equal("bad escape (end of pattern) at position 6")
    end
  end

  describe "comment text is not pattern text (issue #3504)" do
    it "ignores a comment inside a look-behind's alternation, as re does" do
      PythonPattern.python_error("(?<=a(?#|x)|b)c").must_be_nil
      PythonPattern.python_error("(?<=a(?#|x)b)c").must_be_nil
      PythonPattern.python_error("(?<=a(?#\\))b)c").must_be_nil
    end

    it "still rejects a look-behind whose width differs around a comment" do
      PythonPattern.python_error("(?<=a(?#x)|bb)c").must_equal("look-behind requires fixed-width pattern")
      PythonPattern.python_error("(?#x)(?<=a|bb)c").must_equal("look-behind requires fixed-width pattern")
    end

    it "ignores a range-looking comment and still checks a range outside one" do
      PythonPattern.python_error("(?#[z-a])x").must_be_nil
      PythonPattern.python_error("(?#[z-a)x").must_be_nil
      PythonPattern.python_error("(?#x)[z-a]").must_equal("bad character range z-a at position 6")
    end

    it "ends a comment at an unescaped ')' only, as re's tokenizer does" do
      PythonPattern.python_error("(?#\\))x").must_be_nil
      PythonPattern.python_error("(?#a\\)b)x").must_be_nil
      PythonPattern.python_error("(?#a\\)").must_equal("missing ), unterminated comment at position 0")
      PythonPattern.python_error("(?#abc").must_equal("missing ), unterminated comment at position 0")
    end

    it "blanks an escaped ')' out of the PCRE2 text, keeping the char count" do
      scan = PythonPattern.scan("(?#\\))x")
      scan.error.must_be_nil
      scan.translated.must_equal("(?#  )x")
    end
  end

  describe "\\N{NAME} class-range endpoints (issue #3505)" do
    it "accepts a \\N{NAME} endpoint on either side of a range, as re does" do
      PythonPattern.python_error("[a-\\N{EM DASH}]x").must_be_nil
      PythonPattern.python_error("[a-\\N{EM DASH}z]").must_be_nil
      PythonPattern.python_error("[\\N{EM DASH}-\\N{EM DASH}]").must_be_nil
      PythonPattern.python_error("[\\N{SPACE}-\\N{EM DASH}]").must_be_nil
    end

    it "rejects a reversed range starting at \\N{NAME}, worded with the \\N token as re words it" do
      PythonPattern.python_error("[\\N{EM DASH}-a]x").must_equal("bad character range \\N-a at position 10")
      PythonPattern.python_error("x[\\N{EM DASH}-a]").must_equal("bad character range \\N-a at position 11")
      PythonPattern.python_error("[\\N{EM DASH}-\\N{SPACE}]").must_equal("bad character range \\N-\\N at position 17")
    end

    it "rejects a category endpoint next to \\N{NAME}" do
      PythonPattern.python_error("[\\N{EM DASH}-\\d]").must_equal("bad character range \\N-\\d at position 10")
      PythonPattern.python_error("[\\d-\\N{EM DASH}]").must_equal("bad character range \\d-\\N at position 10")
    end
  end

  describe "conditional groups and group names (issue #3506)" do
    it "refers to a missing group the way re does" do
      PythonPattern.python_error("(?(1)a|b)").must_equal("invalid group reference 1 at position 3")
      PythonPattern.python_error("(x)(?(3)a|b)(y)").must_equal("invalid group reference 3 at position 6")
      PythonPattern.python_error("(?(0)a|b)").must_equal("bad group number at position 3")
      PythonPattern.python_error("(?(n)a|b)").must_equal("unknown group name 'n' at position 3")
    end

    it "accepts forward, open and named references outside a look-behind" do
      PythonPattern.python_error("(a(?(1)x|y))").must_be_nil
      PythonPattern.python_error("(?(2)a|b)(x)(y)").must_be_nil
      PythonPattern.python_error("(x)(?(1)a|b)").must_be_nil
      PythonPattern.python_error("(x)(?(01)a|b)").must_be_nil
      PythonPattern.python_error("(?P<n>x)(?(n)a|b)").must_be_nil
      PythonPattern.python_error("(?P<a>x(?(a)y|z))").must_be_nil
      PythonPattern.python_error("(?P<é>x)(?(é)a|b)").must_be_nil
    end

    it "refers to a group inside a look-behind the way re does" do
      PythonPattern.python_error("(?<=(?(1)a|b))(x)").must_equal("cannot refer to an open group at position 9")
      PythonPattern.python_error("(a)(?<=(?(1)a|b)|c)x").must_be_nil
      PythonPattern.python_error("(a)(?<=(?(1)a)|c)x").must_equal("look-behind requires fixed-width pattern")
    end

    it "words a malformed condition the way re does" do
      PythonPattern.python_error("(?(1x)a|b)(x)").must_equal("bad character in group name '1x' at position 3")
      PythonPattern.python_error("(?()a)").must_equal("missing group name at position 3")
      PythonPattern.python_error("(?(1").must_equal("missing ), unterminated name at position 3")
      PythonPattern.python_error("(x)(?( 1)a|b)").must_equal("bad character in group name ' 1' at position 6")
      PythonPattern.python_error("(x)(?(+1)a|b)").must_equal("bad character in group name '+1' at position 6")
    end

    it "takes only ASCII digits as a numbered condition, as re does" do
      PythonPattern.python_error("(x)(?(\u0661)a|b)").must_equal("bad character in group name '\u0661' at position 6")
    end

    it "words truncated group and \\N syntax the way re does" do
      PythonPattern.python_error("\\N{").must_equal("missing character name at position 3")
      PythonPattern.python_error("(?P<").must_equal("missing group name at position 4")
      PythonPattern.python_error("(?P=").must_equal("missing group name at position 4")
    end

    it "rejects a group name that is not a Python identifier" do
      PythonPattern.python_error("(?P<€>x)").must_equal("bad character in group name '€' at position 4")
      PythonPattern.python_error("(?P<a€>x)").must_equal("bad character in group name 'a€' at position 4")
      PythonPattern.python_error("(?P<1a>x)").must_equal("bad character in group name '1a' at position 4")
      PythonPattern.python_error("(?P<·>x)").must_equal("bad character in group name '·' at position 4")
      PythonPattern.python_error("(?P<\u0663>x)").must_equal("bad character in group name '\u0663' at position 4")
    end

    it "accepts a Unicode group name that is a Python identifier" do
      PythonPattern.python_error("(?P<é>x)").must_be_nil
      PythonPattern.python_error("(?P<_1>x)").must_be_nil
      PythonPattern.python_error("(?P<ǅa>x)").must_be_nil
      PythonPattern.python_error("(?P<中文>x)").must_be_nil
      PythonPattern.python_error("(?P<a\u0663>x)").must_be_nil
    end

    it "checks a named backreference's name the way re does" do
      PythonPattern.python_error("(?P=€)").must_equal("bad character in group name '€' at position 4")
      PythonPattern.python_error("(?P=)").must_equal("missing group name at position 4")
      PythonPattern.python_error("(?P=a").must_equal("missing ), unterminated name at position 4")
      PythonPattern.python_error("(?P<é>x)(?P=é)").must_be_nil
    end
  end
end
