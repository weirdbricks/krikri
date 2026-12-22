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
      # reported position is the source ')' (4), not the translated one
      # (6, two chars later after the inserted backslash).
      PythonPattern.python_error("[:x:])").must_equal("unbalanced parenthesis at position 4")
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
  end
end
