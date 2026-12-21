require "../minitest_helper"
require "../../src/krikri/plugin_helpers/find_mode_filter"

# find:'s mode:/exact_mode: filter, ported from Ansible's own
# mode_filter/_symbolic_mode_to_octal source and verified against real
# ansible-core 2.21.6.
private alias FindModeFilter = Krikri::PluginHelpers::FindModeFilter

describe FindModeFilter do
  describe ".parse_mode" do
    it "parses octal strings the way Python int(mode, 8) + stat.S_IMODE does" do
      FindModeFilter.parse_mode("0644").must_equal(0o644)
      FindModeFilter.parse_mode("644").must_equal(0o644)
      FindModeFilter.parse_mode("0o644").must_equal(0o644)
      FindModeFilter.parse_mode(" 644 ").must_equal(0o644)
      FindModeFilter.parse_mode("6_4").must_equal(0o64)
    end

    it "parses symbolic = assignments (ansible-doc's own example shape)" do
      FindModeFilter.parse_mode("u=rw,g=r,o=r").must_equal(0o644)
    end

    it "parses a= and bare = as all-targets shorthand" do
      FindModeFilter.parse_mode("a=r").must_equal(0o444)
      FindModeFilter.parse_mode("=rw", 0o022).must_equal(0o644)
    end

    it "applies the process umask to an empty-user clause like os.umask" do
      FindModeFilter.parse_mode("=rwx", 0o022).must_equal(0o755)
      FindModeFilter.parse_mode("=rwx", 0o002).must_equal(0o775)
    end

    it "leaves unspecified targets at 0" do
      FindModeFilter.parse_mode("u=rwx").must_equal(0o700)
    end

    it "supports the full chmod grammar (+, -, X, s, t and u/g/o copy)" do
      FindModeFilter.parse_mode("u+x").must_equal(0o100)
      FindModeFilter.parse_mode("g+w").must_equal(0o020)
      FindModeFilter.parse_mode("u=rw-x+X,g=r-x+X,o=r-x+X").must_equal(0o644)
      FindModeFilter.parse_mode("u=rwx,g=rx,o=").must_equal(0o750)
      FindModeFilter.parse_mode("u+s,g+s,o+t").must_equal(0o7000)
      FindModeFilter.parse_mode("u=rw,g=u,o=g").must_equal(0o666)
    end

    it "raises Python's ValueError wording for a malformed symbolic mode" do
      ex = assert_raises(FindModeFilter::SymbolicModeError) do
        FindModeFilter.parse_mode("999")
      end
      ex.message.must_equal("bad symbolic permission for mode: 999")

      ex2 = assert_raises(FindModeFilter::SymbolicModeError) do
        FindModeFilter.parse_mode("u=rw/")
      end
      ex2.message.must_equal("bad symbolic permission for mode: u=rw/")
    end

    it "rejects a negative mode with stat.S_IMODE's error wording" do
      ex = assert_raises(FindModeFilter::SymbolicModeError) do
        FindModeFilter.parse_mode("-1")
      end
      ex.message.must_equal("can't convert negative value to unsigned int")
      FindModeFilter.parse_mode("-0").must_equal(0)
    end
  end

  describe ".matches?" do
    it "exact_mode: true requires an identical mode" do
      FindModeFilter.matches?(0o644, "0644", true).must_equal(true)
      FindModeFilter.matches?(0o755, "0644", true).must_equal(false)
    end

    it "exact_mode: false matches if ANY requested bit is present (Ansible's own bitwise-AND semantics, not a full-superset check)" do
      FindModeFilter.matches?(0o600, "0644", false).must_equal(true)
      FindModeFilter.matches?(0o100, "044", false).must_equal(false)
    end

    it "raises on an unparseable mode string" do
      assert_raises(FindModeFilter::SymbolicModeError) do
        FindModeFilter.matches?(0o644, "u+x/", true)
      end
    end
  end
end
