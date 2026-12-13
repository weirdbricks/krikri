require "openssl"
require "./python_lib_gate"

module Krikri
  module PluginHelpers
    # URLPreflight - the failures Ansible's fetch_url reports BEFORE
    # urllib ever opens the URL, shared by the uri and get_url plugins.
    #
    # Ansible builds a request in three steps that all happen before
    # a single byte goes out (the Ansible module's Request.open, 2.19.11):
    #
    #   1. _configure_auth() - with use_gssapi: true the module imports
    #      python-gssapi, and a host without it raises MissingModuleError
    #      (fetch_url's own `except MissingModuleError` handler, whose
    #      result carries the message ALONE - no url, no status).
    #   2. make_context() - opens ca_path (ssl.create_default_context's
    #      cafile=), applies ciphers: (set_ciphers on the joined list) and
    #      loads client_cert:/client_key: (load_cert_chain). A missing or
    #      unusable file raises an OSError, an unusable cipher list an
    #      SSLError; both are OSError subclasses, so fetch_url's
    #      `except OSError` handler folds them into
    #      info['msg'] = "Connection failure: <str(ex)>" with status -1.
    #   3. urllib.request.Request(url) - a URL with no type at all raises
    #      ValueError("unknown url type: '<url>'"), which fetch_url
    #      re-raises through fail_json(msg=..., **info) with
    #      info = {url, status: -1}. A URL that DOES have a type but no
    #      handler (gopher://..., "127.0.0.1:80/x" - Python's type split
    #      does not require an RFC scheme) instead dies later, in
    #      urllib's own UnknownHandler, with
    #      URLError('unknown url type: <type>') - so it comes back as
    #      info['msg'] = "Request failed: <urlopen error unknown url
    #      type: <type>>" with status -1, i.e. the same info dict the
    #      OSError half below produces.
    #
    # The order matters as much as the checks: make_context runs before
    # the URL is parsed, so a task carrying BOTH a bogus ciphers: list and
    # a scheme-less url reports the cipher failure. Each module's own
    # module-side logic (get_url's dest/checksum skip, uri's
    # creates:/removes: skip) runs even earlier - see the call sites.
    #
    # Deliberately NOT emulated: the content-level OpenSSL errors a
    # non-PEM (or empty) ca_path raises ("[X509:
    # NO_CERTIFICATE_OR_CRL_FOUND] ...") - those carry CPython source
    # line numbers and vary per interpreter build, so matching them
    # would be guesswork. The client chain is the exception (issue
    # #2666): make_context loads it on EVERY request, http included, so
    # a chain load_cert_chain rejects fails the task before urllib
    # parses the URL; the 4093/4114 split between the cert read and the
    # key read is pinned to the CPython build this host's ansible runs
    # (the same pin #certificate_verify_reason's _ssl.c:1147 makes).
    module URLPreflight
      # How the calling module has to shape its own result around the
      # message - the three handlers above do NOT produce the same keys.
      enum Kind
        # MissingModuleError: {changed: false, msg} and nothing else.
        MissingLibrary
        # fetch_url's info dict for an OSError: the caller formats its own
        # module-level message around "Connection failure: ..." and adds
        # url/dest/elapsed (get_url) or url/status/elapsed/redirected/
        # content (uri) - see the call sites.
        ConnectionFailure
        # ValueError from urllib: {msg, url, status: -1}. Also reused for
        # the http.client ASCII-encode failure on a non-ASCII request
        # target, whose fetch_url result carries the same keys.
        UnknownUrlType
        # URLError from urllib's UnknownHandler: a URL that HAS a type
        # no default handler serves (gopher://..., "127.0.0.1:80/x") is
        # not a Request-construction failure - the request object builds
        # fine and dies at open() - so it arrives as info['msg'] with
        # status -1, the same dict the OSError half above produces.
        UnknownUrlScheme
      end

      record Failure, kind : Kind, msg : String

      # The URL types urllib's default opener actually has a handler
      # for (urllib.request's own default handler list).
      URL_TYPES = %w(http https ftp file data)

      # The `ciphers` is the OpenSSL cipher-list string the real params join
      # into ("all ciphers are joined in order with ':'", get_url's own
      # docs) - nil or empty means "don't set them", in which case
      # Ansible skips set_ciphers entirely.
      #
      # The `method` is the HTTP verb the request line would carry. It is
      # part of the string Python ASCII-encodes (and so of the reported
      # failure position), and it is not always GET: get_url HEADs the URL
      # under --check (get_url.py's `method = 'HEAD' if module.check_mode
      # else 'GET'`), uri uses its method: param.
      def self.check(
        url : String,
        method : String = "GET",
        ciphers : String? = nil,
        ca_path : String? = nil,
        client_cert : String? = nil,
        client_key : String? = nil,
        use_gssapi : Bool = false,
      ) : Failure?
        if use_gssapi
          gssapi_failure.try { |failure| return failure }
        end

        # make_context's own order: cafile first, then the cipher list,
        # then the client certificate chain.
        context_failure(ca_path, ciphers, client_cert, client_key).try { |failure| return failure }

        if type = url_type(url)
          unless URL_TYPES.includes?(type)
            return Failure.new(Kind::UnknownUrlScheme, "Request failed: <urlopen error unknown url type: #{type}>")
          end
        else
          return Failure.new(Kind::UnknownUrlType, "unknown url type: '#{url}'")
        end

        control_character_failure(url, type).try { |failure| return failure }
        non_ascii_target_failure(url, type, method).try { |failure| return failure }

        nil
      end

      # http.client.putrequest refuses a request-target containing
      # [\x00-\x20\x7f] before connecting; fetch_url's catch-all folds the
      # InvalidURL into info['msg'] with status -1 (the same dict shape as
      # the other ConnectionFailure-style failures, no status_code).
      private def self.control_character_failure(url : String, type : String?) : Failure?
        return nil unless type == "http" || type == "https"
        target = request_target(url)
        found = target.each_char.find { |char| char.ord <= 0x20 || char.ord == 0x7f }
        return nil unless found
        repr = target.gsub("\\", "\\\\").gsub("\n", "\\n").gsub("\r", "\\r").gsub("\t", "\\t")
        found_repr = case found
                     when '\n' then "\\n"
                     when '\r' then "\\r"
                     when '\t' then "\\t"
                     else           found.to_s
                     end
        Failure.new(Kind::ConnectionFailure,
          "An unknown error occurred: URL can't contain control characters. '#{repr}' (found at least '#{found_repr}')")
      end

      # A non-ASCII byte in the request target never reaches the network at
      # all: http.client's putrequest encodes the whole request line as
      # ASCII and the encode raises UnicodeEncodeError, which fetch_url's
      # catch-all folds into the same info dict as the ValueError above -
      # {msg, url, status: -1}, no dest/elapsed. The request line is
      # "<method> <target> HTTP/1.1", so the reported position is the
      # target's char index plus the method AND its trailing space - NOT a
      # fixed "GET " prefix. Verified against real ansible-core: the
      # inofix.acme-tiny-sign NBSP URL
      # ("https://raw.githubusercontent.com/diafygi/acme-tiny/master/acme\u{a0}tiny.py")
      # reports "position 35" under --check, where the GET request line
      # for the same target reports 34 - get_url.py's
      # `method = 'HEAD' if module.check_mode else 'GET'` alone explains
      # the one (round29908300).
      private def self.non_ascii_target_failure(url : String, type : String?, method : String) : Failure?
        return nil unless type == "http" || type == "https"
        target = request_target(url)
        chars = target.chars
        start = chars.index { |char| char.ord > 0x7f }
        return nil unless start
        stop = start
        while stop + 1 < chars.size && chars[stop + 1].ord > 0x7f
          stop += 1
        end
        prefix = method.size + 1
        position = prefix + start
        if start == stop
          Failure.new(Kind::UnknownUrlType,
            "'ascii' codec can't encode character '#{python_char_repr(chars[start])}' in position #{position}: ordinal not in range(128)")
        else
          Failure.new(Kind::UnknownUrlType,
            "'ascii' codec can't encode characters in position #{position}-#{prefix + stop}: ordinal not in range(128)")
        end
      end

      # Python repr's own rendering of the offending character: printable
      # characters (as str.isprintable judges) stay literal, everything
      # else becomes the \xNN/\uNNNN/\UNNNNNNNN escape.
      private def self.python_char_repr(char : Char) : String
        return char.to_s if python_printable?(char)
        ord = char.ord
        if ord <= 0xff
          "\\x#{ord.to_s(16, precision: 2, upcase: false)}"
        elsif ord <= 0xffff
          "\\u#{ord.to_s(16, precision: 4, upcase: false)}"
        else
          "\\U#{ord.to_s(16, precision: 8, upcase: false)}"
        end
      end

      # An approximation of str.isprintable for the codepoints that show up
      # unencoded in request targets: the Unicode control/format/separator
      # categories (Cc, Cf, Cs, Zl, Zp, Zs except ASCII space, plus
      # unassigned) are non-printable, everything else prints as itself.
      private def self.python_printable?(char : Char) : Bool
        ord = char.ord
        return false if ord < 0x20 || ord == 0x7f
        return false if ord >= 0x80 && ord <= 0xa0
        return false if ord == 0xad
        case ord
        when 0x1680, 0x180e, 0x2000..0x200f, 0x2028..0x202f, 0x205f..0x2064,
             0x2066..0x206f, 0x3000, 0xfeff, 0xfff9..0xfffb
          false
        else
          true
        end
      end

      # The request-target http.client would put on the wire: everything
      # after the type colon, minus any fragment, and with an empty or
      # query-only remainder turned into the "/" the real request would
      # carry (http.client itself does the "/"-padding on empty targets).
      private def self.request_target(url : String) : String
        rest = url.partition(":")[2]
        rest = rest.partition("#")[0]
        target = if rest.starts_with?("//")
                   after = rest[2..]
                   idx = after.index(/[\/?]/)
                   idx ? after[idx..] : ""
                 else
                   rest
                 end
        target = "/" + target if target.empty? || target.starts_with?("?")
        target
      end

      # Python's own type split - urllib.request._splittype's
      # `([^/:]+):` - returns everything up to the first colon, whatever
      # it is made of (it does NOT require an RFC scheme, so
      # "127.0.0.1:80/x" types as "127.0.0.1"), or nil when the URL
      # carries no colon at all. nil is the ValueError half of the two
      # unknown-URL-type failures (Request's own _parse), a type no
      # handler serves is the URLError half (UnknownHandler).
      private def self.url_type(url : String) : String?
        head, separator, _ = url.partition(":")
        return nil if separator.empty?
        return nil if head.empty? || head.includes?("/")
        head.downcase
      end

      # The _configure_auth half: use_gssapi: on a host whose python cannot
      # import gssapi. A python that vanished between the two probes (or
      # refuses to run at all) must not crash the task - Ansible's own
      # message needs an interpreter path to be worth anything, so with
      # none found the check simply passes.
      private def self.gssapi_failure : Failure?
        python = python_interpreter
        return nil unless python
        begin
          probe = Process.run(python, {"-c", "import gssapi"}, error: Process::Redirect::Close)
          return nil if probe.success?
        rescue
          return nil
        end
        missing_library_failure(python)
      end

      # The make_context half, in its own order: cafile (its own open),
      # then set_ciphers, then load_cert_chain. The cipher list is
      # applied BEFORE the client certificate chain is loaded
      # (ansible-core 2.19.11's the Ansible module make_context), so a
      # task carrying BOTH a garbage ciphers: list and a
      # client_cert:/client_key: that do not exist reports the cipher
      # failure, not the missing file - live-verified vs 2.19.11 on
      # get_url with ciphers: [yrsmlh, uajhkq, dygslx] plus
      # client_cert: /tmp/kpg-work/out3.cfg (absent): "Connection
      # failure: ('No cipher can be selected.',)", and with the same
      # missing client_cert but a real cipher name: "Connection failure:
      # [Errno 2] No such file or directory". Checking the chain first
      # reported the file error for both (kpg31 sweep sigs 3a256df85682
      # and 7c51dac085e3, get_url and uri).
      private def self.context_failure(ca_path, ciphers, client_cert, client_key) : Failure?
        if ca_path
          file_error(ca_path).try { |error| return connection_failure(error) }
        end

        if ciphers && !ciphers.empty? && !ciphers_select_anything?(ciphers)
          return connection_failure("('No cipher can be selected.',)")
        end

        # client_key is only ever read as load_cert_chain's keyfile=, and
        # that call only happens when client_cert is given - a task with a
        # client_key alone has its file never opened by Ansible
        # (live-verified vs 2.19.11: get_url with only a missing client_key:
        # still reaches the request).
        if client_cert
          if error = file_error(client_cert)
            return connection_failure(error)
          end
          if client_key && (error = file_error(client_key))
            return connection_failure(error)
          end
          # Content, not just existence: load_cert_chain reads the file
          # here even for a plain http:// URL, so junk fails before the
          # request (issue #2666). An unreadable-or-absent file was
          # already answered above with its OSError wording.
          if (ssl_error = client_chain_ssl_error(client_cert, client_key))
            return connection_failure(ssl_error)
          end
        end

        nil
      end

      # load_cert_chain's verdict, asked of libssl directly so the
      # classification follows the actual parse: no BEGIN CERTIFICATE
      # block (junk, empty, DER, a bare key) is CPython's certificate
      # read failing at _ssl.c:4093; a certificate that parses but whose
      # key (separate file, or the one bundled in the same file) is
      # absent, unparsable or mismatched fails at the key read,
      # _ssl.c:4114. Both line numbers are this host's CPython 3.13
      # build's (live-verified vs ansible-core 2.21.6); they move
      # between interpreter builds, so a target on another build may
      # print a different number for the same failure.
      private def self.client_chain_ssl_error(client_cert : String, client_key : String?) : String?
        context = OpenSSL::SSL::Context::Client.new
        begin
          context.certificate_chain = client_cert
        rescue
          return "[SSL] PEM lib (_ssl.c:4093)"
        end
        # load_cert_chain reads the KEY file before parsing it against
        # the certificate: a junk cert with a junk key still fails at
        # the certificate read (4093, live-verified), while a parsed
        # cert whose key is junk, absent or mismatched fails here.
        key_path = client_key || client_cert
        begin
          context.private_key = key_path
        rescue
          return "[SSL] PEM lib (_ssl.c:4114)"
        end
        nil
      end

      # Ansible's own missing_required_lib wording (basic.py's
      # _handle_missing_required_lib), the same shape nsupdate.cr and
      # aws_module_args.cr already emit for gssapi and boto3: the
      # hostname, the interpreter the module would have run under, the
      # reason and the doc URL.
      private def self.missing_library_failure(python : String) : Failure
        Failure.new(Kind::MissingLibrary,
          Krikri.missing_required_lib_message("gssapi", python, "This is required for use_gssapi=True. See https://pypi.org/project/gssapi/ for more info."))
      end

      private def self.connection_failure(error : String) : Failure
        Failure.new(Kind::ConnectionFailure, "Connection failure: #{error}")
      end

      # str(OSError) for the file-level failures the two OpenSSL entry
      # points raise. Anything readable is passed through to the real
      # request (see this module's comment on content-level errors).
      private def self.file_error(path : String) : String?
        return nil if File.file?(path) && File::Info.readable?(path)
        return "[Errno 21] Is a directory" if File.directory?(path)
        return "[Errno 13] Permission denied" if File.exists?(path)
        "[Errno 2] No such file or directory"
      end

      # SSL_CTX_set_cipher_list's own verdict, asked through the same
      # libssl the target's python would ask: python's ssl module raises
      # SSLError("No cipher can be selected.") when the call selects
      # nothing, Crystal raises OpenSSL::Error with libssl's own (much
      # more specific, and version-dependent) message - only the verdict
      # needs to agree, the text is Python's. Verified to agree with
      # python 3.13 on garbage names, TLS1.3-only names and real OpenSSL
      # cipher strings alike.
      private def self.ciphers_select_anything?(ciphers : String) : Bool
        context = OpenSSL::SSL::Context::Client.new
        context.ciphers = ciphers
        true
      rescue
        false
      end

      # Ansible runs the module under the interpreter it discovered
      # for the host; aws_module_args.cr's boto3 gate asks python3 for
      # its own sys.executable the same way, and that is the path
      # Ansible's message quotes.
      private def self.python_interpreter : String?
        ["python3", "python"].each do |name|
          io = IO::Memory.new
          # Process.run RAISES (rather than reporting a non-zero status)
          # for a name the PATH cannot resolve, and a target with only
          # python3 must not die on the second attempt.
          status = begin
            Process.run(name, {"-c", "import sys; print(sys.executable)"},
              output: io, error: Process::Redirect::Close)
          rescue
            next
          end
          path = io.to_s.strip
          return path if status.success? && !path.empty?
        end
        nil
      end
    end
  end
end
