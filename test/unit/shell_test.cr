require "../minitest_helper"
require "../../src/krikri/shell"

# The one shared shell-quoting primitive (was four independently-maintained
# copies - one of which, PluginHelpers::IptablesCommand's, had drifted into a
# double-backslash escape that broke any comment containing an apostrophe).
describe Krikri::Shell do
  describe ".single_quote" do
    it "wraps a plain value in single quotes" do
      Krikri::Shell.single_quote("hello").must_equal("'hello'")
    end

    it "escapes an embedded single quote using the POSIX '\\'' convention" do
      Krikri::Shell.single_quote("it's").must_equal("'it'\\''s'")
    end

    it "survives every shell metacharacter - the quoted value must round-trip through bash unchanged" do
      # Round-trip through a real /bin/bash -c like the remote path does
      # (SSHManager.exec wraps commands in `bash -c <quoted>`, and
      # LocalExecutor.exec routes metacharacter-bearing strings through
      # the same shape), so the spec proves actual shell semantics, not
      # just string shape.
      nasty = "it's a $(rm -rf /tmp/x); `id` & | foo;bar\\baz * ? [x] ~ $HOME \"dq\""
      stdout = IO::Memory.new
      process = Process.new("/bin/bash", ["-c", "printf %s #{Krikri::Shell.single_quote(nasty)}"], output: stdout)
      process.wait
      stdout.to_s.must_equal(nasty)
    end

    it "handles an empty string" do
      Krikri::Shell.single_quote("").must_equal("''")
    end

    it "handles a value that is only single quotes (round-trips through bash)" do
      value = "'''"
      stdout = IO::Memory.new
      process = Process.new("/bin/bash", ["-c", "printf %s #{Krikri::Shell.single_quote(value)}"], output: stdout)
      process.wait
      stdout.to_s.must_equal(value)
    end
  end

  describe ".quote_arg" do
    it "leaves single well-formed argv tokens byte-identical" do
      Krikri::Shell.quote_arg("docker.io/library/nginx:1.25").must_equal("docker.io/library/nginx:1.25")
      Krikri::Shell.quote_arg("/usr/bin/podman").must_equal("/usr/bin/podman")
      Krikri::Shell.quote_arg("7.2").must_equal("7.2")
    end

    it "never lets a value word-split into extra arguments" do
      Krikri::Shell.quote_arg("img --authfile=/x").must_equal("'img --authfile=/x'")
      Krikri::Shell.quote_arg("a\tb").must_equal("'a\tb'")
      Krikri::Shell.quote_arg("").must_equal("''")
    end

    it "quotes shell metacharacters" do
      Krikri::Shell.quote_arg("x; touch /tmp/pwned; #").must_equal("'x; touch /tmp/pwned; #'")
      Krikri::Shell.quote_arg("it's").must_equal("'it'\\''s'")
    end

    it "quotes Unicode letters like shlex.quote's re.ASCII safe class (#3729)" do
      # Crystal's PCRE2 compiles `\w` with UCP, so a `\w`-based safe
      # class left Unicode letters/digits bare where Python's
      # shlex.quote reports them quoted.
      Krikri::Shell.quote_arg("é").must_equal("'é'")
      Krikri::Shell.quote_arg("/tmp/sé").must_equal("'/tmp/sé'")
      Krikri::Shell.quote_arg("café").must_equal("'café'")
    end
  end

  describe ".quote_if_needed" do
    it "leaves shlex-safe tokens byte-identical (bare words, IPs/CIDRs, port lists)" do
      Krikri::Shell.quote_if_needed("any").must_equal("any")
      Krikri::Shell.quote_if_needed("192.168.1.0/24").must_equal("192.168.1.0/24")
      Krikri::Shell.quote_if_needed("80,443").must_equal("80,443")
      Krikri::Shell.quote_if_needed("ESTABLISHED,RELATED").must_equal("ESTABLISHED,RELATED")
    end

    it "quotes whitespace, empty and non-ASCII exactly like shlex.quote (#3729)" do
      # shlex.quote's safe class is ASCII-only and has no whitespace or
      # empty-string exemption. The old bare space/tab/empty behavior
      # let a value word-split into extra argv elements at call sites
      # embedding it as one flag value (firewalld's --zone=), and the
      # empty string dropped out of the argv entirely.
      Krikri::Shell.quote_if_needed("10 20").must_equal("'10 20'")
      Krikri::Shell.quote_if_needed("a\tb").must_equal("'a\tb'")
      Krikri::Shell.quote_if_needed("trusted --add-service=ssh").must_equal("'trusted --add-service=ssh'")
      Krikri::Shell.quote_if_needed("").must_equal("''")
      Krikri::Shell.quote_if_needed("é").must_equal("'é'")
    end

    it "single-quotes anything carrying a shell metacharacter, with the apostrophe escaped" do
      Krikri::Shell.quote_if_needed("x; touch /tmp/pwned; #").must_equal("'x; touch /tmp/pwned; #'")
      Krikri::Shell.quote_if_needed("it's").must_equal("'it'\\''s'")
      Krikri::Shell.quote_if_needed("$(id)").must_equal("'$(id)'")
      Krikri::Shell.quote_if_needed("a\nb").must_equal("'a\nb'")
    end

    it "round-trips a metacharacter-bearing value through bash unchanged" do
      nasty = "it's a $(id > /tmp/krikri-spec-quote-pwn); `id` | foo;bar"
      stdout = IO::Memory.new
      process = Process.new("/bin/bash", ["-c", "printf %s #{Krikri::Shell.quote_if_needed(nasty)}"], output: stdout)
      process.wait
      stdout.to_s.must_equal(nasty)
      File.exists?("/tmp/krikri-spec-quote-pwn").must_equal(false)
    end
  end

  # Python shlex.split posix mode: what Ansible modules (e.g.
  # podman_image's pull_extra_args) apply to multi-argument string params
  # before handing tokens to run_command's argv.
  describe ".shlex_split" do
    it "splits on whitespace" do
      Krikri::Shell.shlex_split("--quiet --tls-verify=false").must_equal(["--quiet", "--tls-verify=false"])
      Krikri::Shell.shlex_split("  a   b ").must_equal(["a", "b"])
      Krikri::Shell.shlex_split("").must_equal([] of String)
    end

    it "splits only on ASCII space, tab, CR and LF, like Python shlex" do
      Krikri::Shell.shlex_split("a\u00a0b").must_equal(["a\u00a0b"])
      Krikri::Shell.shlex_split("a\vb").must_equal(["a\vb"])
      Krikri::Shell.shlex_split("a\fb").must_equal(["a\fb"])
      Krikri::Shell.shlex_split("a\tb\r\nc").must_equal(["a", "b", "c"])
    end

    it "treats single-quoted runs as literal (quotes removed)" do
      Krikri::Shell.shlex_split("--creds 'my user'").must_equal(["--creds", "my user"])
    end

    it "honors double-quote backslash escapes only for backslash and quote" do
      Krikri::Shell.shlex_split(%q(a "b\"c\$d`e")).must_equal(["a", "b\"c\\$d`e"])
      Krikri::Shell.shlex_split(%q("b\"c\$d`e")).must_equal(["b\"c\\$d`e"])
      Krikri::Shell.shlex_split(%q("a\$b")).must_equal(["a\\$b"])
      Krikri::Shell.shlex_split(%q("a\\b")).must_equal(["a\\b"])
    end

    it "backslash outside quotes escapes the next character" do
      Krikri::Shell.shlex_split(%q(a\ b c)).must_equal(["a b", "c"])
    end

    it "every token survives a bash round-trip when quoted with single_quote" do
      tokens = Krikri::Shell.shlex_split(%q{--x 'a;b' "c$(id)d" plain})
      tokens.must_equal(["--x", "a;b", "c$(id)d", "plain"])
      quoted = tokens.map { |t| Krikri::Shell.single_quote(t) }.join(" ")
      stdout = IO::Memory.new
      Process.new("/bin/bash", ["-c", "printf '%s\\n' #{quoted}"], output: stdout).wait
      stdout.to_s.split("\n").reject(&.empty?).must_equal(tokens)
    end

    it "raises shlex's ValueError text on malformed quoting" do
      {"files/hello.sh\\" => "No escaped character",
       "a \"b\\"          => "No escaped character",
       "a 'b"             => "No closing quotation",
       "a \"b"            => "No closing quotation",
      }.each do |input, expected|
        ex = assert_raises(Krikri::Shell::ShlexError) { Krikri::Shell.shlex_split(input) }
        ex.message.must_equal(expected)
      end
    end
  end
end
