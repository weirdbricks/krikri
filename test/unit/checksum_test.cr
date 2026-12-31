require "../minitest_helper"
require "../../src/krikri/plugin_helpers/checksum"

# The grammar expectations below are the ones get_url's integration tests
# pin against real ansible-core output (test/integration/get_url_test.cr):
# the \W strip (issue #858), the single-bare-hex-line sha*sums variant
# (githubixx.kubectl's dl.k8s.io shape) and the "Unable to find a checksum
# for file '%s' in '%s'" wording. They are restated here at the pure-logic
# level so the extracted helper can be exercised without a plugin process.
private HEX       = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
private OTHER_HEX = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"

describe Krikri::PluginHelpers::Checksum do
  describe ".parse" do
    it "lowercases a literal hex value and hands the algorithm over verbatim" do
      spec = Krikri::PluginHelpers::Checksum.parse("SHA256:ABCDEF0123456789")

      # get_url.py splits on the first ':' and passes the name to
      # digest_from_file verbatim - "SHA256:..." stays "SHA256" here (and
      # fails later exactly like "sha256:..." if the name is unknown),
      # while only the VALUE is normalized.
      spec.algorithm.must_equal("SHA256")
      spec.hex.must_equal("abcdef0123456789")
      spec.url.must_be_nil
    end

    it "strips every non-word character out of the value (issue #858)" do
      # A regex_search backref renders as "sha256:['<hash>']"; the strip
      # makes it still verify.
      spec = Krikri::PluginHelpers::Checksum.parse("sha256:['#{HEX}']")
      spec.hex.must_equal(HEX)

      # Whitespace inside the value goes too (re.sub(r'\W+', '', ...)
      # removes spaces as well as punctuation).
      Krikri::PluginHelpers::Checksum.parse("sha256: #{HEX} ").hex.must_equal(HEX)
    end

    it "detects the URL form by scheme and leaves the value unfetched" do
      %w[http:// https:// ftp:// file:].each do |scheme|
        value = "#{scheme}example.com/sums.txt"
        spec = Krikri::PluginHelpers::Checksum.parse("sha256:#{value}")

        spec.algorithm.must_equal("sha256")
        spec.hex.must_be_nil
        spec.url.must_equal(value)
      end
    end

    it "treats a non-url scheme as a (nonsense) literal, not a second fetch" do
      # Ansible's own is_url() gate is scheme-based too (http, https,
      # ftp, file), so "gopher://..." reaches the hex check - and fails
      # it there rather than triggering a fetch.
      assert_raises(Krikri::PluginHelpers::Checksum::InvalidFormatError) do
        Krikri::PluginHelpers::Checksum.parse("sha256:gopher://example.com/sums")
      end
    end

    it "rejects a value that is neither a URL nor a hex digest" do
      # get_url.py's int(checksum, 16) after the \W strip.
      error = assert_raises(Krikri::PluginHelpers::Checksum::InvalidFormatError) do
        Krikri::PluginHelpers::Checksum.parse("sha256:[zz]")
      end
      error.message.must_equal("The checksum format is invalid")
    end

    it "rejects a param with no colon, per get_url.py's split semantics" do
      # Python's checksum.split(':', 1) raises ValueError for a
      # colon-less param; get_url answers that with its own "The checksum
      # parameter has to be in format <algorithm>:<checksum>" message
      # (it keeps that pre-check), while Crystal's partition yields an
      # empty value that fails the hex check here.
      assert_raises(Krikri::PluginHelpers::Checksum::InvalidFormatError) do
        Krikri::PluginHelpers::Checksum.parse(HEX)
      end
    end

    it "rejects an empty value, like get_url.py's int('', 16)" do
      assert_raises(Krikri::PluginHelpers::Checksum::InvalidFormatError) do
        Krikri::PluginHelpers::Checksum.parse("sha256:")
      end
    end
  end

  describe ".resolve" do
    it "returns a single bare hex line, lowercased" do
      # The dl.k8s.io "<binary>.sha512" shape: one line, nothing but the
      # hash (githubixx.kubectl).
      recorded_url = ""
      recorded_dest = ""
      result = Krikri::PluginHelpers::Checksum.resolve(
        Krikri::PluginHelpers::Checksum.parse("sha512:http://example.com/file.txt.sha512"),
        "http://example.com/file.txt",
      ) do |url, dest|
        recorded_url = url
        recorded_dest = dest
        File.write(dest, "#{HEX.upcase}\n")
      end

      result.must_equal(HEX)
      recorded_url.must_equal("http://example.com/file.txt.sha512")
      # The helper owns the temp path it hands the downloader and deletes
      # it afterwards (the wont_be_empty pins that the downloader really
      # ran with a path before the existence check is meaningful).
      recorded_dest.wont_be_empty
      File.exists?(recorded_dest).must_equal(false)
    end

    it "matches the sha*sums entry for the target basename, with and without the binary-mode star" do
      sums = "#{HEX}  file.txt\n#{OTHER_HEX}  other.txt\n"
      spec = Krikri::PluginHelpers::Checksum.parse("sha256:http://example.com/sums.txt")

      Krikri::PluginHelpers::Checksum.resolve(spec, "http://example.com/file.txt") do |_url, dest|
        File.write(dest, sums)
      end.must_equal(HEX)

      # sha256sum(1)'s binary mode marks the filename with a leading "*".
      Krikri::PluginHelpers::Checksum.resolve(spec, "http://example.com/file.txt") do |_url, dest|
        File.write(dest, "#{HEX} *file.txt\n")
      end.must_equal(HEX)
    end

    it "matches the sums entry on the basename of a full-path filename" do
      sums = "#{HEX}  /some/where/file.txt\n"
      spec = Krikri::PluginHelpers::Checksum.parse("sha256:http://example.com/sums.txt")

      # The line's filename column may itself be a path (or carry a ./
      # prefix); only its File.basename is compared, per get_url.py.
      Krikri::PluginHelpers::Checksum.resolve(spec, "http://example.com/file.txt") do |_url, dest|
        File.write(dest, sums)
      end.must_equal(HEX)

      Krikri::PluginHelpers::Checksum.resolve(spec, "http://example.com/file.txt") do |_url, dest|
        File.write(dest, "#{HEX}  ./file.txt\n")
      end.must_equal(HEX)
    end

    it "raises EntryNotFoundError when the fetched file holds no entry for the target" do
      recorded_dest = ""
      error = assert_raises(Krikri::PluginHelpers::Checksum::EntryNotFoundError) do
        Krikri::PluginHelpers::Checksum.resolve(
          Krikri::PluginHelpers::Checksum.parse("sha256:http://example.com/sums.txt"),
          "http://example.com/file.txt",
        ) do |_url, dest|
          recorded_dest = dest
          File.write(dest, "#{OTHER_HEX}  other.txt\n")
        end
      end

      # get_url.py's wording, with the checksum url masked in the message
      # exactly where get_url masks it; the raw pieces stay available for
      # a plugin that assembles its own message.
      error.target_basename.must_equal("file.txt")
      error.checksum_url.must_equal("http://example.com/sums.txt")
      error.message.must_equal(
        "Unable to find a checksum for file 'file.txt' in 'http://example.com/sums.txt'"
      )
      # The temp file is cleaned up on the failure path too.
      recorded_dest.wont_be_empty
      File.exists?(recorded_dest).must_equal(false)
    end

    it "raises EntryNotFoundError for a sums file with no usable lines at all" do
      assert_raises(Krikri::PluginHelpers::Checksum::EntryNotFoundError) do
        Krikri::PluginHelpers::Checksum.resolve(
          Krikri::PluginHelpers::Checksum.parse("sha256:http://example.com/sums.txt"),
          "http://example.com/file.txt",
        ) do |_url, dest|
          File.write(dest, "\n\n")
        end
      end
    end

    it "rejects a sums entry whose hash is not a hex digest" do
      # The \W strip / hex validation applies to the RESOLVED value too -
      # get_url's post-resolution int(checksum, 16) check produced
      # "The checksum format is invalid" for this shape.
      assert_raises(Krikri::PluginHelpers::Checksum::InvalidFormatError) do
        Krikri::PluginHelpers::Checksum.resolve(
          Krikri::PluginHelpers::Checksum.parse("sha256:http://example.com/sums.txt"),
          "http://example.com/file.txt",
        ) do |_url, dest|
          File.write(dest, "zzz  file.txt\n")
        end
      end
    end

    it "wraps a downloader failure in FetchError, carrying the original and the checksum url" do
      boom = RuntimeError.new("boom")
      recorded_dest = ""
      error = assert_raises(Krikri::PluginHelpers::Checksum::FetchError) do
        Krikri::PluginHelpers::Checksum.resolve(
          Krikri::PluginHelpers::Checksum.parse("sha256:http://user:pass@example.com/sums.txt"),
          "http://example.com/file.txt",
        ) do |_url, dest|
          recorded_dest = dest
          # A partial write before the failure must not survive either.
          File.write(dest, "partial")
          raise boom
        end
      end

      # get_url reproduces its fetch-failure result shape from these two:
      # the original exception (its HTTPDownload::FetchError kind/status/
      # info_msg) and the RAW checksum url (the message masks it).
      error.original.must_be_same_as(boom)
      error.checksum_url.must_equal("http://user:pass@example.com/sums.txt")
      error.message.must_equal("failed to fetch checksum file: http://****:****@example.com/sums.txt")
      recorded_dest.wont_be_empty
      File.exists?(recorded_dest).must_equal(false)
    end

    it "refuses a literal-form spec" do
      # resolve is the URL-form resolver; parse's literal output carries
      # no url to fetch.
      spec = Krikri::PluginHelpers::Checksum.parse("sha256:#{HEX}")
      assert_raises(ArgumentError) do
        Krikri::PluginHelpers::Checksum.resolve(spec, "http://example.com/file.txt") do |_url, dest|
          File.write(dest, "")
        end
      end
    end
  end
end
