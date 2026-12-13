require "socket"
require "openssl"
require "./socket_connect"

module Krikri
  module PluginHelpers
    # RedisClient - the RESP2 client behind plugins/redis.cr, the native
    # port of community.general.redis.
    #
    # The Ansible module reaches the server through redis-py's
    # StrictRedis. This engine carries no Python client libraries (the
    # same reason KNOWN_MISSING rules out the redis fact-cache backend),
    # so the handful of commands the module actually issues - PING, AUTH,
    # CONFIG GET/SET, the replica (SLAVEOF) and flush commands - are
    # spoken over the wire directly.
    class RedisClient
      # A parsed reply: simple/bulk string, integer, nil (a null bulk or
      # null array), or a nested array.
      alias Reply = String | Int64 | Nil | Array(Reply)

      # redis-py's ConnectionError text for every way the socket can fail
      # to come up. The module puts this straight into its own
      # "unable to connect to database: <text>" failure.
      class ConnectionError < Exception
      end

      # A "-ERR ..."-style reply: redis-py raises ResponseError carrying
      # the server's own text, and the module reports it the same way.
      class ResponseError < Exception
      end

      # The error codes redis-py's Parser.parse_error knows. A reply that
      # starts with one of them loses the code (and the space after it)
      # before the exception carries the text: real Ansible reports
      # "CONFIG SET failed (possibly related to argument 'dir') - can't
      # set protected config" with no "ERR " in front, live-verified
      # against redis 7 and redis-py 8.2.0.
      ERROR_CODES = Set{
        "ERR", "OOM", "WRONGPASS", "EXECABORT", "LOADING", "NOSCRIPT", "READONLY",
        "NOAUTH", "NOPERM", "ASK", "TRYAGAIN", "MOVED", "CLUSTERDOWN", "CROSSSLOT",
        "MASTERDOWN",
      }

      getter host : String
      getter port : Int32

      # A plain Socket for a cleartext connection, an
      # OpenSSL::SSL::Socket::Client when tls is set - both are IO.
      @socket : IO?

      def initialize(@host : String, @port : Int32,
                     @username : String? = nil, @password : String? = nil,
                     @db : Int32? = nil, @tls : Bool = false,
                     @validate_certs : Bool = true, @ca_certs : String? = nil,
                     @client_cert_file : String? = nil, @client_key_file : String? = nil)
        @socket = nil
      end

      def connect : Nil
        raw = open_socket
        @socket = @tls ? tls_wrap(raw) : raw
        authenticate
        # redis-py's Connection sends SELECT at connect time only for a
        # non-zero db (StrictRedis's own on_connect hook).
        send_command("SELECT", @db.to_s) if @db.try(&.!= 0)
        nil
      end

      def close : Nil
        @socket.try(&.close)
        @socket = nil
      rescue
        @socket = nil
      end

      # redis-py's ping(): PING answers +PONG (and an error reply is what
      # the module's connect check reports).
      def ping : Bool
        send_command("PING") == "PONG"
      end

      # redis-py's config_get: the flat [name, value] array as a hash.
      def config_get(name : String) : Hash(String, String)
        reply = send_command("CONFIG", "GET", name)
        entries = reply.as?(Array(Reply))
        raise ResponseError.new("Protocol error: CONFIG GET returned #{reply.inspect}") unless entries

        result = Hash(String, String).new
        index = 0
        while index + 1 < entries.size
          key = entries[index].as?(String)
          value = entries[index + 1].as?(String)
          result[key] = value if key && value
          index += 2
        end
        result
      end

      def config_set(name : String, value : String) : Nil
        send_command("CONFIG", "SET", name, value)
      end

      # redis-py's info(): the "field:value" bulk reply as a hash. Values
      # stay text here; the numeric fields redis-py parses into ints are
      # converted by the plugin's own comparisons.
      def info : Hash(String, String)
        text = send_command("INFO").as?(String)
        return Hash(String, String).new unless text

        fields = Hash(String, String).new
        text.each_line do |line|
          next if line.empty?
          index = line.index(':') || next
          fields[line[0, index]] = line[(index + 1)..]
        end
        fields
      end

      def slaveof(master_host : String, master_port : Int32) : Nil
        send_command("SLAVEOF", master_host, master_port.to_s)
      end

      def slaveof_master : Nil
        send_command("SLAVEOF", "NO", "ONE")
      end

      def flushall : Nil
        send_command("FLUSHALL")
      end

      def flushdb : Nil
        send_command("FLUSHDB")
      end

      private def authenticate : Nil
        password = @password || return
        if username = @username
          send_command("AUTH", username, password)
        else
          send_command("AUTH", password)
        end
      end

      # The live connection, or redis-py's own text for a client that never
      # got one / the server hung up on.
      private def socket : IO
        @socket || raise ConnectionError.new("Connection closed by server.")
      end

      # Opens the TCP connection, translating a failed one into the exact
      # text redis-py's Connection._error_message produces: the kernel's
      # own errno and strerror, which is what the module's
      # "unable to connect to database: ..." carries.
      private def open_socket : Socket
        PluginHelpers::SocketConnect.open(@host, @port)
      rescue ex : Socket::ConnectError
        raise ConnectionError.new(connect_error_message(ex.os_error.as?(Errno)))
      rescue ex : Socket::Addrinfo::Error
        raise ConnectionError.new(gai_error_message(ex))
      end

      private def connect_error_message(errno : Errno?) : String
        return "Error connecting to #{@host}:#{@port}." unless errno
        "Error #{errno.value} connecting to #{@host}:#{@port}. #{errno.message}."
      end

      # A getaddrinfo failure keeps its own (negative) code and text:
      # redis-py lets socket.gaierror's own str through.
      private def gai_error_message(ex : Socket::Addrinfo::Error) : String
        code = ex.os_error.as?(Errno).try(&.value.to_i32)
        return "Error connecting to #{@host}:#{@port}." if code.nil? || code >= 0
        "Error #{code} connecting to #{@host}:#{@port}. #{String.new(LibC.gai_strerror(code))}."
      end

      private def tls_wrap(socket : Socket) : IO
        context = OpenSSL::SSL::Context::Client.new
        context.verify_mode = @validate_certs ? OpenSSL::SSL::VerifyMode::PEER : OpenSSL::SSL::VerifyMode::NONE
        if ca_certs = @ca_certs
          context.ca_certificates = ca_certs
        end
        if cert_file = @client_cert_file
          context.certificate_chain = cert_file
        end
        if key_file = @client_key_file
          context.private_key = key_file
        end
        OpenSSL::SSL::Socket::Client.new(socket, context: context, sync_close: true, hostname: @host)
      end

      # Writes one command as a RESP array of bulk strings, then reads its
      # reply.
      private def send_command(*args : String) : Reply
        buffer = IO::Memory.new
        buffer << '*' << args.size << "\r\n"
        args.each do |arg|
          buffer << '$' << arg.bytesize << "\r\n" << arg << "\r\n"
        end
        socket.write(buffer.to_slice)

        read_reply
      end

      private def read_reply : Reply
        line = read_line
        case line[0]?
        when '+' then line.byte_slice(1)
        when '-' then raise error_reply(line.byte_slice(1))
        when ':' then line.byte_slice(1).to_i64
        when '$' then read_bulk(line.byte_slice(1))
        when '*' then read_array(line.byte_slice(1))
        else
          raise ResponseError.new("Protocol error: unexpected reply #{line.inspect}")
        end
      end

      # redis-py's Parser.parse_error: a leading known error code is
      # dropped (with its space) before the exception carries the text.
      private def error_reply(text : String) : ResponseError
        code, _, remainder = text.partition(' ')
        ResponseError.new(ERROR_CODES.includes?(code) ? remainder : text)
      end

      private def read_bulk(length_text : String) : Reply
        length = length_text.to_i? || 0
        return nil if length < 0

        payload = Bytes.new(length)
        socket.read_fully(payload)
        read_line # the payload's own trailing CRLF
        String.new(payload)
      end

      private def read_array(count_text : String) : Reply
        count = count_text.to_i? || 0
        return nil if count < 0

        replies = Array(Reply).new(count)
        count.times { replies << read_reply }
        replies
      end

      private def read_line : String
        line = socket.gets("\r\n", true)
        raise ConnectionError.new("Connection closed by server.") unless line
        line
      end
    end
  end
end
