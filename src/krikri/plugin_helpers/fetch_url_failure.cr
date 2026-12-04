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
      # fetch_url's info['msg'] for an exception urls.py reports through
      # its OSError branch, or nil for one it has no branch for - the
      # caller then keeps its own message, as it must for its own
      # pre-flight raises.
      #
      # A timeout is NOT answered here: its text depends on the URL scheme
      # (ssl words a read timeout differently from a plain socket), which
      # only the caller knows.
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
