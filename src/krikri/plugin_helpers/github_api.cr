require "http/client"
require "uri"
require "json"
require "base64"
require "./socket_connect"
require "./tls_backend"
require "./urllib_redirect"
require "./http_response_compat"

module Krikri
  module PluginHelpers
    # GithubApi - a thin GitHub REST JSON GET helper for the
    # github_release_install plugin (issue #3790).
    #
    # Deliberately NOT an HTTPDownload extension: the plugin needs the
    # response itself on non-2xx too - GitHub's rate-limit headers
    # (x-ratelimit-remaining, retry-after) and the error JSON body
    # ({"message": ...} on 403/429/404) are what the plugin reports,
    # so nothing may be swallowed here. Asset downloads still go
    # through HTTPDownload (same User-Agent, proxy support).
    #
    # The redirect, proxy and hop conventions mirror
    # plugin_helpers/http_download.cr: manual redirect following
    # (Crystal's HTTP::Client does not follow redirects itself), the
    # urllib redirect code set via UrllibRedirect, per-hop proxy
    # re-dispatch with no_proxy bypass, and `Accept-Encoding:
    # identity` so Crystal's client never negotiates Content-Encoding
    # on its own. The Bearer token behaves like Ansible fetch_url's
    # unredirected_headers: it rides on the FIRST request only and is
    # stripped on every redirect hop (GitHub API 301s on repo renames;
    # release-asset URLs 302 to objects.githubusercontent.com, which
    # must never see the token). The token never appears in an error
    # message or in the returned data.
    module GithubApi
      DEFAULT_API_BASE      = "https://api.github.com"
      DEFAULT_TIMEOUT       = 10.seconds
      DEFAULT_MAX_REDIRECTS = 5

      # The User-Agent real Ansible sends for URL fetches, and the
      # Accept GitHub's REST API recommends.
      USER_AGENT = "ansible-httpget"
      ACCEPT     = "application/vnd.github+json"

      # Page size of the release-list endpoint (prerelease mode).
      RELEASES_PER_PAGE = 100

      # GET /repos/{owner}/{repo}/releases/latest - owner and repo are
      # path-segment-encoded so a stray '?', '#' or space in them cannot
      # reshape the request (the plugin's repo_param rejects those too;
      # this is the second layer).
      def self.latest_release_path(owner : String, repo : String) : String
        "/repos/#{URI.encode_path_segment(owner)}/#{URI.encode_path_segment(repo)}/releases/latest"
      end

      # GET /repos/{owner}/{repo}/releases/tags/{tag} - the tag is
      # URL-encoded because tags may contain '/' or '+'.
      def self.release_by_tag_path(owner : String, repo : String, tag : String) : String
        "/repos/#{URI.encode_path_segment(owner)}/#{URI.encode_path_segment(repo)}/releases/tags/#{URI.encode_path_segment(tag)}"
      end

      # GET /repos/{owner}/{repo}/releases?per_page=100 (prerelease
      # mode: the plugin walks the page for the newest non-draft
      # release with at least one asset).
      def self.releases_path(owner : String, repo : String) : String
        "/repos/#{URI.encode_path_segment(owner)}/#{URI.encode_path_segment(repo)}/releases?per_page=#{RELEASES_PER_PAGE}"
      end

      # One API response, returned for 2xx AND non-2xx alike: the
      # plugin reads status_code / headers / body to surface the
      # rate-limit fields and GitHub's error JSON.
      record Response,
        status_code : Int32,
        headers : HTTP::Headers,
        body : String do
        def success? : Bool
          status_code >= 200 && status_code < 300
        end

        def json : JSON::Any
          JSON.parse(body)
        end
      end

      # A request that never reached an HTTP response: connection,
      # TLS, proxy or redirect-cap failure, or an unusable token.
      # The message never contains the token.
      class Error < Exception
      end

      # GET *path* under *base* - the plugin's `_api_base` seam,
      # defaulting to DEFAULT_API_BASE - and return the response for
      # ANY status. *token*, when given and non-empty, rides as
      # `Authorization: Bearer <token>` on the first request only.
      #
      # *http_proxy*/*https_proxy*/*no_proxy* follow the same
      # convention as HTTPDownload::Options: the caller picks the
      # values out of its own env sources (the task environment
      # overlay over ENV); nil/empty means "no proxy for that
      # scheme", and the setting is re-evaluated per hop.
      #
      # Raises Error on a connection-level failure or when the
      # redirect cap is exceeded; never raises for an HTTP status.
      def self.get(
        base : String,
        path : String,
        *,
        token : String? = nil,
        http_proxy : String? = nil,
        https_proxy : String? = nil,
        no_proxy : String? = nil,
        max_redirects : Int32 = DEFAULT_MAX_REDIRECTS,
      ) : Response
        validate_token!(token)
        url = join_url(base, path)
        redirects_left = max_redirects
        first_hop = true

        loop do
          uri = begin
            URI.parse(url)
          rescue ex
            raise Error.new("GitHub API request URL is not a valid URL: #{ex.message}")
          end
          scheme = uri.scheme
          unless scheme == "http" || scheme == "https"
            raise Error.new("GitHub API request URL is not http(s): #{url}")
          end

          proxy = effective_proxy(uri, http_proxy, https_proxy, no_proxy)
          client : HTTP::Client? = nil
          begin
            # Inside the protected region: a direct client connects on
            # construction, so a refused/unreachable target must be
            # wrapped like any other hop failure.
            client, request_target, host_header = client_and_target(uri, proxy)
            headers = request_headers(token, first_hop)
            headers = proxied_request_headers(headers, host_header, proxy)
            response = client.exec_compat("GET", request_target, headers: headers)

            if (target = redirect_target(response))
              if redirects_left <= 0
                raise Error.new("GitHub API request to #{url} exceeded #{max_redirects} redirects")
              end
              url = resolve_redirect(uri, target)
              redirects_left -= 1
              first_hop = false
              next
            end

            # Explicit return: the Response is the loop body's value,
            # and a bare expression here would just loop again.
            return Response.new(
              status_code: response.status_code,
              headers: response.headers,
              body: response.body,
            )
          rescue ex : Error
            raise ex
          rescue ex
            # Connection-level failure. The message names the host
            # and the underlying exception only - request headers
            # (and so the token) never enter it.
            raise Error.new("GitHub API request to #{uri.host || url} failed: #{ex.message || ex.class.name}")
          ensure
            close_quietly(client)
          end
        end
      end

      # Per-hop request headers, rebuilt on every hop so the
      # Authorization header (first hop only) is the unredirected
      # header: every redirect hop goes out without it, exactly like
      # Ansible fetch_url's unredirected_headers.
      private def self.request_headers(token : String?, first_hop : Bool) : HTTP::Headers
        headers = HTTP::Headers.new
        headers["User-Agent"] = USER_AGENT
        headers["Accept"] = ACCEPT
        # Mirror HTTPDownload: an explicit identity encoding keeps
        # Crystal's client from negotiating (and validating)
        # Content-Encoding on its own.
        headers["Accept-Encoding"] = "identity"
        if first_hop && token && !token.empty?
          headers["Authorization"] = "Bearer #{token}"
        end
        headers
      end

      # A token carrying control characters could inject headers (or
      # be echoed by a lower layer's error); reject it up front,
      # without ever naming the token. GitHub tokens are printable
      # ASCII.
      private def self.validate_token!(token : String?) : Nil
        return unless token
        if token.bytes.any? { |byte| byte < 0x21 || byte > 0x7e }
          raise Error.new("GitHub API token contains invalid characters")
        end
      end

      # base + path with exactly one '/' between them: the path
      # helpers all return absolute paths, but a caller-supplied path
      # without a leading slash, or a base with a trailing one (or a
      # path prefix), still joins cleanly.
      private def self.join_url(base : String, path : String) : String
        base = base.rstrip('/')
        path = path.starts_with?('/') ? path : "/#{path}"
        "#{base}#{path}"
      end

      # The redirect set the existing HTTPDownload path follows
      # (301/302/303/307, plus 308 - the modern-stdlib default) with a
      # non-empty Location; GitHub API 301s happen on repo renames.
      private def self.redirect_target(response : HTTP::Client::Response) : String?
        location = response.headers["Location"]?
        return nil if location.nil? || location.empty?
        return nil unless UrllibRedirect.follows_code?(response.status_code, follows_308: true)
        location
      end

      private def self.resolve_redirect(base : URI, location : String) : String
        URI.parse(location).absolute? ? location : base.resolve(location).to_s
      end

      # Mirror HTTPDownload.proxied_request_headers: a proxied hop
      # names the ORIGIN in Host (the client's default would name the
      # proxy), and a proxy URL carrying credentials gets
      # Proxy-Authorization.
      private def self.proxied_request_headers(headers : HTTP::Headers, host_header : String, proxy : URI?) : HTTP::Headers
        return headers unless proxy

        headers["Host"] = host_header unless headers.has_key?("Host")
        if (user = proxy.user) && !user.empty?
          password = proxy.password || ""
          headers["Proxy-Authorization"] = "Basic #{Base64.strict_encode("#{user}:#{password}")}"
        end
        headers
      end

      # Mirror HTTPDownload.close_quietly: a close failure must never
      # replace the response (or the error) the hop produced.
      private def self.close_quietly(client : HTTP::Client?) : Nil
        client.try(&.close)
      rescue
        nil
      end

      # Mirror HTTPDownload.effective_proxy: per-hop, per-scheme proxy
      # selection with no_proxy bypass, re-evaluated on every hop so a
      # redirect to another host is re-dispatched exactly like urllib
      # re-dispatches each redirect.
      private def self.effective_proxy(
        uri : URI,
        http_proxy : String?,
        https_proxy : String?,
        no_proxy : String?,
      ) : URI?
        return nil unless uri.host

        raw = case uri.scheme.to_s
              when "https" then https_proxy
              else              http_proxy
              end
        raw = raw.to_s.strip
        return nil if raw.empty?
        return nil if proxy_bypass?(uri.host, no_proxy)

        proxy_authority_uri(raw)
      end

      # Mirror HTTPDownload.proxy_authority_uri: a proxy value with no
      # scheme ("not-a-url", "host:3128") is an authority, not a URL -
      # so it connects to that host on port 80.
      private def self.proxy_authority_uri(raw : String) : URI
        parsed = URI.parse(raw)
        return parsed if parsed.host

        authority = raw.rpartition('@')[2]
        host_part, _, port_part = authority.rpartition(':')
        if !host_part.empty? && (port = port_part.to_i?)
          URI.new(scheme: "http", host: host_part, port: port)
        else
          URI.new(scheme: "http", host: authority, port: 80)
        end
      end

      # Mirror HTTPDownload.proxy_bypass?: no_proxy is a comma-separated
      # host-suffix list, a bare '*' bypasses everything, and each entry
      # matches the request host as a suffix once its leading dots are
      # stripped.
      private def self.proxy_bypass?(host : String?, no_proxy : String?) : Bool
        return false unless no_proxy && !no_proxy.strip.empty?

        entries = no_proxy.split(',')
        return true if entries.includes?("*")

        hostname = (host || "localhost").downcase
        entries.any? do |entry|
          entry = entry.strip.downcase.lstrip('.')
          !entry.empty? && hostname.ends_with?(entry)
        end
      end

      # Mirror HTTPDownload.client_and_target: the stdlib HTTP::Client
      # has no proxy support, so the proxy hop is hand-run here and the
      # client is pointed at the socket this code opened. A plain-http
      # request goes to the proxy as an absolute-form request target
      # (RFC 7230 5.3.2); an https one is tunneled with CONNECT and the
      # client runs over the tunnel's TLS, SNI included. Returns the
      # client, the request target, and the Host header a proxied hop
      # must name (empty for a direct client, which sets its own).
      private def self.client_and_target(uri : URI, proxy : URI?) : Tuple(HTTP::Client, String, String)
        return direct_client(uri), uri.request_target, "" unless proxy

        scheme_is_https = uri.scheme == "https"
        origin_host = uri.host || ""
        origin_port = uri.port || (scheme_is_https ? 443 : 80)
        proxy_host = proxy.host || ""
        proxy_port = proxy.port || 80

        socket = proxy_socket(proxy_host, proxy_port)

        if scheme_is_https
          connect_tunnel(socket, origin_host, origin_port, proxy)
          # Same SNI + trailing-dot strip the stdlib client applies on
          # its own direct connect.
          io : IO = TLSBackend.wrap_tls_socket(socket, TLSBackend.new_context, origin_host.rchop('.'))
        else
          io = socket
        end
        socket.read_timeout = DEFAULT_TIMEOUT
        socket.write_timeout = DEFAULT_TIMEOUT

        # The host/port args only shape the Host header - the request
        # goes over the socket we opened, the header names the origin.
        host_header = origin_port == (scheme_is_https ? 443 : 80) ? origin_host : "#{origin_host}:#{origin_port}"
        target = scheme_is_https ? uri.request_target : URI.new(uri.scheme, uri.host, uri.port, uri.request_target).to_s
        {HTTP::Client.new(io, origin_host, origin_port), target, host_header}
      end

      private def self.direct_client(uri : URI) : HTTP::Client
        client = HTTP::Client.new(uri, tls: TLSBackend.tls_arg(uri))
        client.connect_timeout = DEFAULT_TIMEOUT
        client.read_timeout = DEFAULT_TIMEOUT
        client
      end

      private def self.proxy_socket(host : String, port : Int32) : ::Socket
        SocketConnect.open(host, port, DEFAULT_TIMEOUT)
      rescue ex
        raise Error.new("GitHub API proxy connection to #{host}:#{port} failed: #{ex.message || ex.class.name}")
      end

      # Mirror HTTPDownload.connect_tunnel: the CONNECT hop that turns
      # the proxy connection into a tunnel for https. On anything but a
      # 200 the tunnel fails with the proxy's own status text.
      private def self.connect_tunnel(socket : ::Socket, host : String, port : Int32, proxy : URI) : Nil
        request = String.build do |io|
          io << "CONNECT #{host}:#{port} HTTP/1.1\r\n"
          io << "Host: #{host}:#{port}\r\n"
          if (user = proxy.user) && !user.empty?
            password = proxy.password || ""
            io << "Proxy-Authorization: Basic #{Base64.strict_encode("#{user}:#{password}")}\r\n"
          end
          io << "\r\n"
        end
        socket.write_timeout = DEFAULT_TIMEOUT
        socket.read_timeout = DEFAULT_TIMEOUT
        socket.write(request.to_slice)

        head = read_connect_response_head(socket)
        parts = head.lines.first?.try(&.split) || [] of String
        unless parts.size >= 2 && parts[1] == "200"
          raise Error.new("GitHub API proxy tunnel failed: #{parts.skip(1).join(" ")}")
        end
      end

      # Mirror HTTPDownload.read_connect_response_head: reads the
      # CONNECT response head byte-wise up to its \r\n\r\n end, so the
      # TLS handshake that follows starts on clean response bytes.
      private def self.read_connect_response_head(socket : ::Socket) : String
        head = IO::Memory.new
        buffer = Bytes.new(1)
        while head.size < 16_384
          got = socket.read(buffer)
          raise IO::EOFError.new("EOF while reading the CONNECT response") if got == 0
          head.write(buffer)
          break if head.to_s.ends_with?("\r\n\r\n")
        end
        head.to_s
      end
    end
  end
end
