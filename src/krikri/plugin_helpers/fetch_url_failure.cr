require "socket"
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
