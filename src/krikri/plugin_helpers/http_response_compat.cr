require "http/client"

module Krikri
  module PluginHelpers
    # Workaround for Crystal's HTTP::Client response parser turning a
    # bodyless status carrying a Content-Length header into a fatal
    # ArgumentError.
    #
    # HTTP::Client::Response.from_io? picks BodyType::Mandatory for a
    # status that allows a body, but leaves every other status on
    # BodyType::OnDemand. OnDemand still honors Content-Length, building
    # a FixedLengthContent body that Response#initialize then rejects
    # with "Status 304 should not have a body". Python's urllib
    # (http.client) ignores Content-Length on 304/204/1xx - those
    # statuses never carry a body - and real servers (www.haproxy.org
    # among them) answer a conditional GET with 304 plus the resource's
    # own Content-Length. Parse them as Prohibited so get_url's 304
    # not-modified branch (and uri's error responses) sees the response
    # Python sees.
    module HttpResponseCompat
      def self.parse(io : IO, ignore_body : Bool = false, decompress : Bool = true, & : HTTP::Client::Response -> T) : T? forall T
        line = io.gets(4096, chomp: true)
        return nil unless line

        pieces = line.split(3)
        raise "Invalid HTTP response" if pieces.size < 2

        http_version = HTTP.validate_version(pieces[0])
        status_code = pieces[1].to_i?
        unless status_code && 100 <= status_code < 1000
          raise "Invalid HTTP status code: #{pieces[1]}"
        end

        status = HTTP::Status.new(status_code)
        status_message = pieces[2]? ? pieces[2].chomp : ""
        body_type = HTTP::Client::Response.mandatory_body?(status) && !ignore_body ? HTTP::BodyType::Mandatory : HTTP::BodyType::Prohibited

        HTTP.parse_headers_and_body(io, body_type: body_type, decompress: decompress) do |headers, body|
          return yield HTTP::Client::Response.new(status, nil, headers, status_message, http_version, body)
        end
        nil
      end
    end
  end
end

class HTTP::Client
  # Same contract as #exec(request) { |response| ... } but goes through
  # HttpResponseCompat.parse, which keeps non-mandatory statuses from
  # being given a body (see that module's comment for why).
  def exec_compat(request : HTTP::Request, & : HTTP::Client::Response -> T) : T forall T
    implicit_compression = implicit_compression?(request)

    set_defaults request
    run_before_request_callbacks(request)

    user_exception = nil
    retry_once(request) do
      send_request(request)
      Krikri::PluginHelpers::HttpResponseCompat.parse(io, ignore_body: request.ignore_body?, decompress: implicit_compression) do |response|
        handle_response(response) do
          result = yield response
        rescue ex : Exception
          user_exception = ex
          break
        else
          return result
        end
      end
    end

    raise user_exception if user_exception

    raise IO::EOFError.new("Unexpected end of http response")
  rescue ex : IO::Error
    close
    raise ex
  end

  def exec_compat(method : String, path : String, headers : HTTP::Headers? = nil, body : BodyType = nil, &)
    exec_compat(new_request(method, path, headers, body)) do |response|
      yield response
    end
  end

  # Non-streaming twin of exec_compat: reads the whole body into the
  # response, like #exec(method, path).
  def exec_compat(method : String, path : String, headers : HTTP::Headers? = nil, body : BodyType = nil) : HTTP::Client::Response
    exec_compat(new_request(method, path, headers, body)) do |response|
      response.consume_body_io
      response
    end
  end
end
