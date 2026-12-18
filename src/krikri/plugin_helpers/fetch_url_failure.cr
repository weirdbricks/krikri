require "base64"
require "json"
require "socket"
require "../shell"
require "./python_lib_gate"
require "./socket_connect"

module Krikri
  module PluginHelpers
    # urls.py's exception chain, worded in one place.
    #
    # fetch_url never raises for a failed request: whatever escaped urllib
    # is caught and folded into info['msg'], and the branch it lands in
    # decides the entire message the module above reports - urllib's
    # URLError branch words it "Request failed: <urlopen error ...>", a
    # socket-layer abort its OSError branch words "Connection failure:
    # <str(ex)>". Every module that makes a request of its own has to
    # reproduce that split (get_url through HTTPDownload, uri through its
    # own client), so the split lives here instead of in each of them.
    #
    # Live-verified against ansible-core 2.21.6 with a server that hangs
    # up: a peer closing before a single status-line byte reads "Remote
    # end closed connection without response" (http.client's
    # RemoteDisconnected), a peer resetting mid-flight "[Errno 104]
    # Connection reset by peer" (str(OSError)'s errno + strerror).
    module FetchUrlFailure
      # fetch_url's own bound (urls.py's `def fetch_url(..., timeout=10)`).
      # urlopen applies it to the connect AND to every socket read
      # afterwards, so a connect that never completes, a TLS handshake that
      # stalls and a server that accepts and then sends nothing all give up
      # after 10 seconds. A module that fetches by shelling out to curl
      # inherits none of that unless curl is asked for it, and then reports
      # "changed" where real ansible's task has already failed (issue
      # #2375: deekayen.alremote's alertlogic key URL answered only after
      # ~24s, so krikri imported the key and went on to install the agent
      # while real ansible's rpm_key died in the fetch and never ran the
      # rest of the role).
      TIMEOUT_SECONDS = 10

      # The curl flags that reproduce that bound for a shelled-out fetch:
      # --connect-timeout covers the TCP connect, and a transfer under
      # 1 byte/s for 10 seconds covers a stalled TLS handshake and a server
      # that answers nothing (curl runs the same speed check for http and
      # https alike and aborts both with exit 28). --speed-time rather than
      # --max-time on purpose: urlopen's timeout is per socket operation, so
      # a slow transfer that keeps delivering bytes may run past 10 seconds
      # in total, and --max-time would kill it.
      def self.curl_timeout_args : String
        "--connect-timeout #{TIMEOUT_SECONDS} --speed-limit 1 --speed-time #{TIMEOUT_SECONDS}"
      end

      # The `-w` field that tells the two exit-28 timeouts apart: curl's
      # CONNECT_TIME spans the whole connection establishment (the TCP
      # connect AND the TLS handshake), so it stays 0 when the transfer
      # never got connected and is non-zero once the peer accepted - and
      # then stalled on a read.
      CURL_TIME_CONNECT_FIELD = "%{time_connect}"

      # fetch_url's info['msg'] for a transfer that ran out urlopen's
      # timeout. urlopen raises the timeout out of a socket that never
      # connected, so it reaches ansible as urllib's URLError branch; once
      # connected, the read's timeout is an OSError, which urls.py words
      # "Connection failure: <str(ex)>" with the text of the socket
      # underneath - an SSLSocket says "The read operation timed out" where
      # a plain socket says "timed out" (live-verified against ansible-core
      # 2.21.6 behind a server that never answers).
      def self.timeout_info_msg(scheme : String, connected : Bool) : String
        return "Request failed: <urlopen error timed out>" unless connected

        "Connection failure: #{read_timeout_reason(scheme)}"
      end

      # The timeout an exit-28 curl ran into, or nil for every other exit
      # code so the caller keeps its own message. A connected transfer that
      # stalled on a read is the OSError branch worded by the scheme
      # (#timeout_info_msg); one that never connected is the URLError branch.
      def self.curl_timeout_info_msg(exit_code : Int32, time_connect : Float64, scheme : String) : String?
        return nil unless exit_code == 28

        timeout_info_msg(scheme, connected: time_connect > 0)
      end

      # CPython's own wording for a read timeout, which only the socket under
      # the read decides: an ssl-wrapped read raises "The read operation
      # timed out" and a plain socket read "timed out".
      def self.read_timeout_reason(scheme : String) : String
        scheme.downcase == "https" ? "The read operation timed out" : "timed out"
      end

      # What a fetch's `-w` line reports back, for the timeout branch and the
      # redirect handling the callers build around it: the status code, the
      # CONNECT_TIME (0 when the connection never completed) and whatever the
      # caller asked for after them (apt_key's redirect target, which is empty
      # when the response was not a redirect).
      record CurlWriteOut, code : Int32? = nil, time_connect : Float64 = 0.0, rest : String = ""

      # Parses `<code> <time_connect> <rest...>`. A curl that prints nothing
      # (a test double, an exit before the transfer started) leaves every field
      # at its default, which reads as "the transfer never connected" - the
      # branch whose message does not depend on the URL's scheme.
      def self.parse_write_out(stdout : String) : CurlWriteOut
        status = stdout.strip
        code = status[/\A(\d+)/, 1]?.try(&.to_i?)
        time_connect = status[/\A\d+ ([\d.]+)/, 1]?.try(&.to_f?) || 0.0
        rest = status[/\A\d+ [\d.]+ (.*)\z/m, 1]?.to_s
        CurlWriteOut.new(code: code, time_connect: time_connect, rest: rest)
      end

      # How the probes shell out through a plugin's remote_exec.
      alias RemoteExec = Proc(String, Int32, NamedTuple(exit_code: Int32, stdout: String, stderr: String))

      # The "<urlopen error ...>" text Python's urllib raises when it
      # re-fetches *url* on the target, or nil when no interpreter there
      # can answer. Exactly what fetch_url catches in its URLError branch
      # ("Request failed: %s" % e), so a failed fetch is re-run under the
      # target's own python instead of guessing its wording - which matters
      # most for TLS failures, where the text embeds that build's own
      # CPython source line number (e.g. (_ssl.c:1029)).
      def self.python_urlopen_error_text(url : String, interpreters : Array(String), remote_exec : RemoteExec) : String?
        # base64 keeps the -c script free of quotes/metacharacters of its
        # own: it rides through remote_exec's shell path untouched.
        wrapped = "import base64;exec(base64.b64decode(\"#{Base64.strict_encode(URLOPEN_PROBE_PROGRAM)}\"))"
        interpreters.each do |interpreter|
          result = remote_exec.call("#{interpreter} -c '#{wrapped}' #{Shell.single_quote(url)}", 60)
          # 0 = the probe ran and the fetch raised a urlopen-shaped error
          # (its text on stdout); 1 = it ran but the fetch raised no such
          # error - that verdict is authoritative, so stop rather than
          # consult another interpreter. Anything else (127: no such
          # interpreter) is this candidate failing to run at all.
          next unless result[:exit_code] == 0 || result[:exit_code] == 1
          text = result[:stdout].strip
          return text if text.starts_with?("<urlopen error ")
          return nil
        end
        nil
      end

      # The interpreters to probe with: the one this task's vars pin for its
      # python modules is the interpreter ansible's own fetch_url would run
      # under, so its source line numbers are the ones ansible prints; the
      # unpinned case falls back to ansible's own interpreter-discovery order.
      def self.urlopen_probe_interpreters(vars : Hash(String, JSON::Any)?) : Array(String)
        pinned = Krikri.interpreter_from_vars(vars)
        (pinned ? [pinned] : [] of String) + Krikri::INTERPRETER_FALLBACK
      end

      # Runs urlopen and prints str() of whatever it raised - urllib's own
      # "<urlopen error ...>" wrapping included - or exits 1 for anything
      # that is not one (a scheme urllib refuses before opening, a fetch
      # that even succeeded because this target's CA store differs from
      # curl's).
      URLOPEN_PROBE_PROGRAM = <<-PYTHON
        import sys
        import urllib.request

        try:
            urllib.request.urlopen(sys.argv[1], timeout=30)
        except Exception as e:
            text = str(e)
            if text.startswith("<urlopen error "):
                sys.stdout.write(text)
                sys.exit(0)
        sys.exit(1)
        PYTHON

      # libcrypto's reason text out of curl's "(60) SSL certificate
      # problem: <reason>" line - X509_verify_cert_error_string, which
      # CPython's ssl module prints word for word as the <reason> of its
      # "[SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed" error.
      def self.curl_ssl_problem_reason(stderr : String) : String?
        first = stderr.lines.first? || return nil
        first[/\Acurl: \(60\) SSL certificate problem: (.+)/, 1]?
      end

      # A peer resetting or closing during the TLS handshake (curl 35) reaches
      # urllib as a connection error / SSLError, which fetch_url reports
      # through its URLError branch as "Request failed: <urlopen error ...>" -
      # never curl's own "(35) Recv failure" text. Which errno or _ssl.c line
      # the text names depends on where the handshake died and the target
      # python's build, so the failed fetch is re-run there and its str() rides
      # through verbatim. When no interpreter can answer, rebuild the reset
      # wording from curl's own errno text, the one failure deterministic
      # without a python. Returns the "<urlopen error ...>" segment or nil.
      def self.curl_tls_connect_error(exit_code : Int32, url : String, stderr : String,
                                      interpreters : Array(String), remote_exec : RemoteExec) : String?
        return nil unless exit_code == 35
        if text = python_urlopen_error_text(url, interpreters, remote_exec)
          return text
        end
        if stderr.includes?("Connection reset by peer")
          return "<urlopen error [Errno 104] Connection reset by peer>"
        end
        nil
      end

      # fetch_url's info['msg'] for an exception urls.py reports through
      # its OSError branch, or nil for one it has no branch for - the
      # caller then keeps its own message, as it must for its own
      # pre-flight raises.
      #
      # A timeout is not answered here: as an exception it only exists for
      # the callers that own the socket, and #timeout_info_msg words it for
      # them from the scheme they pass in.
      def self.info_msg(ex : Exception) : String?
        case ex
        when IO::EOFError
          # http.client raises RemoteDisconnected here. Crystal words the
          # same abort "Unexpected end of http response", which urllib
          # never prints, and its own HTTP::Client reports it as an EOF
          # rather than as the closed connection it is.
          "Connection failure: Remote end closed connection without response"
        when IO::Error, Socket::Error
          return nil if ex.is_a?(IO::TimeoutError)

          "Connection failure: #{os_error_text(ex)}"
        end
      end

      # Python's str(OSError) for a socket abort: "[Errno 104] Connection
      # reset by peer", built from the errno the exception carries.
      # Crystal's own message embeds the socket object's inspect ("read
      # (#<TCPSocket:0x7f...>): Connection reset by peer"), which no
      # ansible output ever contains and whose address differs on every
      # run, so that shape must never reach a caller.
      private def self.os_error_text(ex : Exception) : String
        if errno = ex.as?(IO::Error).try(&.os_error).as?(Errno)
          return SocketConnect.python_error_text(errno) unless errno.none?
        end

        socket_message(ex.message.to_s) || ex.class.name
      end

      # The strerror out of Crystal's "<syscall> (<socket inspect>):
      # <strerror>" IO::Error message - the only part python prints - or
      # nil for a message that does not have that shape.
      private def self.socket_message(message : String) : String?
        return nil unless (idx = message.rindex("): "))

        text = message[(idx + 3)..]
        text.empty? ? nil : text
      end
    end
  end
end
