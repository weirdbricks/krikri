require "uri"
require "./url_mask"

module Krikri
  module PluginHelpers
    # The shared "<algorithm>:<hex|url>" checksum-param grammar, extracted
    # from get_url's private parse_checksum/resolve_checksum_url so
    # github_release_install (and any future module) speaks exactly what
    # ansible.builtin.get_url speaks - same partition, same \W-strip
    # (issue #858's regex_search backref renders), same sha*sums lookup
    # rules, same error points.
    #
    # Pure by design: no PluginResult assembly happens here (each plugin
    # maps the typed errors below to its own result shapes), and no HTTP
    # of its own - the caller supplies the downloader block that fetches
    # a URL-form checksum file, so get_url's file://-capable #download and
    # github_release_install's HTTPDownload both fit the same seam.
    #
    # File DIGESTING is deliberately NOT here: hashing dest bytes lives in
    # BasePlugin#native_checksum (which raises
    # Krikri::UnknownHashAlgorithmError on its own).
    module Checksum
      # Base class of the three typed failures parse/resolve raise, so a
      # caller that only cares that "the checksum param went wrong" can
      # rescue one class.
      class Error < Exception
      end

      # The checksum value is neither a valid hex digest (after the \W
      # strip) nor a URL. Raised by parse for the literal form and by
      # resolve for a resolved hash that fails the same check - get_url.py
      # reaches both through its `int(checksum, 16)` ValueError.
      class InvalidFormatError < Error
        def initialize
          super("The checksum format is invalid")
        end
      end

      # The checksum file was fetched but holds no entry for the target
      # file's basename. Carries the pieces get_url.py's own fail_json
      # names ("Unable to find a checksum for file '%s' in '%s'" - a bare
      # fail_json, no url/dest/elapsed), with the checksum url masked in
      # the message exactly where get_url masks it.
      class EntryNotFoundError < Error
        getter target_basename : String
        getter checksum_url : String

        def initialize(@target_basename : String, @checksum_url : String)
          super("Unable to find a checksum for file '#{@target_basename}' in '#{UrlMask.mask(@checksum_url)}'")
        end
      end

      # Fetching the URL-form checksum file failed. Carries the raw
      # checksum url and the downloader's ORIGINAL exception, so a caller
      # can still reproduce its own fetch-failure result shape (get_url's
      # fetch_failure_result inspects the HTTPDownload::FetchError kind /
      # status / info_msg behind it) from the wrapper.
      class FetchError < Error
        getter checksum_url : String
        getter original : Exception

        def initialize(@checksum_url : String, @original : Exception)
          super("failed to fetch checksum file: #{UrlMask.mask(@checksum_url)}")
        end
      end

      # The parsed form of "<algo>:<value>": exactly one of hex (literal
      # form, already \W-stripped, lowercased and hex-validated) and url
      # (URL form, not yet fetched) is set. `algorithm` is the name as
      # typed - never lowercased or validated here (get_url.py hands it
      # to digest_from_file verbatim, so "SHA1:..." fails there exactly
      # like "sha257:...").
      record Spec, algorithm : String, hex : String?, url : String?

      # Parse a "<algo>:<value>" checksum param. Raises InvalidFormatError
      # when the value is neither a URL nor a valid hex digest; a param
      # with no ':' at all makes get_url.py's `checksum.split(':', 1)`
      # raise ValueError (which get_url answers with its own "The checksum
      # parameter has to be in format <algorithm>:<checksum>" message -
      # get_url keeps that pre-check), while here Crystal's partition
      # yields an empty value that fails the hex check below, the same way
      # get_url.py's `int("", 16)` fails into "The checksum format is
      # invalid". An empty VALUE ("sha256:") is likewise InvalidFormatError
      # for the same int() reason.
      def self.parse(param : String) : Spec
        # get_url.py: `algorithm, checksum = checksum.split(':', 1)` - the
        # name is handed over verbatim; only the checksum VALUE is
        # normalized below.
        algorithm, _, value = param.partition(":")

        if url_form?(value)
          return Spec.new(algorithm: algorithm, hex: nil, url: value)
        end

        Spec.new(algorithm: algorithm, hex: normalize(value), url: nil)
      end

      # Resolve the URL form: fetch the checksum file through the caller's
      # downloader (which must raise on failure - anything it raises is
      # wrapped in FetchError, carrying the original) and look the target
      # file's expected hash up in it. Returns the lowercased hex digest,
      # \W-stripped and hex-validated exactly like the literal form (a
      # sums file holding a non-hex hash fails with InvalidFormatError,
      # the same result get_url's post-resolution int() check produced).
      #
      # The temp path handed to the downloader is owned and cleaned up
      # here (ensure), preserving get_url's former cleanup semantics.
      def self.resolve(spec : Spec, target_url : String, &downloader : String, String -> Nil) : String
        checksum_url = spec.url
        if checksum_url.nil?
          raise ArgumentError.new("Checksum.resolve expects a URL-form Spec (parse returned a literal hex)")
        end

        tmp_path = "#{Dir.tempdir}/krikri_checksum_#{Process.pid}_#{Random.rand(1_000_000)}.tmp"
        begin
          begin
            downloader.call(checksum_url, tmp_path)
          rescue ex
            raise FetchError.new(checksum_url, ex)
          end

          target_basename = File.basename(URI.parse(target_url).path)
          lines = File.read_lines(tmp_path).map(&.strip).reject(&.empty?)

          # A checksum-url file holding exactly ONE line that is just a
          # bare hex hash (no filename) - Ansible accepts this shape
          # directly, commonly seen on Kubernetes artifacts (a dl.k8s.io
          # "<binary>.sha512" file holds nothing but the hash). The
          # sha*sums parsing below only matches "<hash> <filename>"
          # lines, so this is a separate case (githubixx.kubectl).
          if lines.size == 1 && lines[0].matches?(/\A[0-9a-fA-F]+\z/)
            return normalize(lines[0])
          end

          lines.each do |line|
            # sha*sums format: "<hex-hash> [*]<filename>" (the optional "*"
            # marks binary mode, per sha256sum(1)).
            hash, _, filename = line.partition(/\s+/)
            next if hash.empty? || filename.empty?
            filename = filename.lstrip('*')
            if File.basename(filename) == target_basename
              return normalize(hash)
            end
          end

          # get_url.py: "Unable to find a checksum for file '%s' in '%s'" -
          # a bare fail_json, no url/dest/elapsed (its module-level result
          # dict is not spread here).
          raise EntryNotFoundError.new(target_basename, checksum_url)
        ensure
          File.delete(tmp_path) if File.exists?(tmp_path)
        end
      end

      # Ansible's own is_url() gate is scheme-based too (http, https, ftp,
      # file), so a "gopher://"-style value is just a (nonsense) literal
      # hash here rather than a second fetch. Whether a detected URL form
      # (file: included) can actually be fetched is the downloader's
      # business: get_url routes through its #download (file:// included),
      # github_release_install's v1 does not support file:// checksums.
      private def self.url_form?(value : String) : Bool
        value.starts_with?("http://") || value.starts_with?("https://") ||
          value.starts_with?("ftp://") || value.starts_with?("file:")
      end

      # get_url.py, right after URL resolution: `checksum =
      # re.sub(r'\W+', '', checksum).lower()` strips EVERY non-word
      # character (anything outside [a-zA-Z0-9_]) out of the expected
      # value, then `int(checksum, 16)` rejects whatever is left that is
      # not a hexdigest ("The checksum format is invalid"). The strip
      # makes a regex_search backref render such as "sha256:['<hash>']"
      # still verify (issue #858, SweBarre.opkssh); the same stripped
      # value is what the mismatch message reports.
      private def self.normalize(value : String) : String
        stripped = value.gsub(/\W/, "").downcase
        unless stripped.matches?(/\A[0-9a-f]+\z/)
          raise InvalidFormatError.new
        end
        stripped
      end
    end
  end
end
