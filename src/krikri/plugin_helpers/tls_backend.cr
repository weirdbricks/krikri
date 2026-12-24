require "http/client"
require "openssl"
require "uri"

# Compile-time TLS backend selection for every HTTP::Client call and
# direct TLS socket this repository wraps through it.
#
# Stock Crystal 1.22 builds HTTP::Client on OpenSSL; the Crimson Knight
# fork builds it on its own Crystal::Beryl TLS. The fork's HTTP::Client
# takes either context explicitly, while stock only accepts OpenSSL, so
# every call site passes a context built here instead of relying on the
# compiler's default.
#
# Selection:
#   - stock compiler                     -> OpenSSL
#   - OpenSSL-built fork                 -> OpenSSL
#   - Beryl-enabled fork (no flag)       -> Beryl (only case Beryl is default)
#   - -Duse_openssl on the fork          -> force OpenSSL
#   - -Duse_beryl                        -> require Beryl (fails clearly otherwise)
module Krikri
  module TLSBackend
    {% if flag?(:use_beryl) && !HTTP::Client.has_constant?("TLSClientContext") %}
      {% raise "-Duse_beryl requires the Crimson Knight Crystal fork (HTTP::Client::TLSClientContext is missing)" %}
    {% end %}
    {% if flag?(:use_beryl) && flag?(:use_openssl) %}
      {% raise "-Duse_beryl and -Duse_openssl are mutually exclusive" %}
    {% end %}
    {% if flag?(:use_beryl) || (!flag?(:use_openssl) && HTTP::Client.has_constant?("TLSClientContext")) %}
      USE_BERYL = true
      alias Context = Crystal::Beryl::TLS::Context::Client
      alias Error = Crystal::Beryl::Error | Crystal::Beryl::TLS::ConnectionFailed
    {% else %}
      USE_BERYL = false
      alias Context = OpenSSL::SSL::Context::Client
      alias Error = OpenSSL::SSL::Error
    {% end %}

    # A fresh TLS client context configured the way the selected backend's
    # own default context is: verify the peer against the system trust
    # store. The fork's default_tls_context allocates a new context per call
    # (only its immutable trust store is shared), so per-request configure
    # mutations never leak between clients.
    def self.new_context : Context
      {% if USE_BERYL %}
        HTTP::Client.default_tls_context
      {% else %}
        OpenSSL::SSL::Context::Client.new
      {% end %}
    end

    # Configures *context* with the Ansible TLS parameters shared by uri,
    # get_url and the other HTTP-based modules.
    def self.configure(
      context : Context,
      *,
      verify_tls : Bool = true,
      ca_path : String? = nil,
      client_cert : String? = nil,
      client_key : String? = nil,
      ciphers : String? = nil,
      allow_server_renegotiation : Bool = false,
    ) : Context
      unless verify_tls
        {% if USE_BERYL %}
          context.verify_mode = Crystal::Beryl::TLS::VerifyMode::None
        {% else %}
          context.verify_mode = OpenSSL::SSL::VerifyMode::NONE
        {% end %}
      end
      context.ca_certificates = ca_path if ca_path
      context.certificate_chain = client_cert if client_cert
      context.private_key = client_key if client_key
      set_ciphers(context, ciphers) if ciphers
      {% unless USE_BERYL %}
        if allow_server_renegotiation
          context.remove_options(OpenSSL::SSL::Options::NO_RENEGOTIATION)
        end
      {% end %}
      context
    end

    # The `tls:` argument to give HTTP::Client for *uri*: an explicit
    # context for https, `false` for plain http. Passing nil for https
    # would let the fork silently pick its Beryl default.
    def self.tls_arg(uri : URI) : Context | Bool
      uri.scheme.try(&.downcase) == "https" ? new_context : false
    end

    # HTTP::Client for *uri* using the selected backend.
    def self.client(uri : URI) : HTTP::Client
      HTTP::Client.new(uri, tls: tls_arg(uri))
    end

    # HTTP::Client for a TLS host (default port 443) using the selected
    # backend. Matches HTTP::Client.new(host, tls: true) without its
    # compiler-dependent default.
    def self.tls_client(host : String, port : Int32? = nil) : HTTP::Client
      context = new_context
      HTTP::Client.new(host, port, tls: context)
    end

    # HTTP::Client.get with the selected backend.
    def self.get(url : String | URI) : HTTP::Client::Response
      uri = url.is_a?(URI) ? url : URI.parse(url)
      HTTP::Client.get(uri, tls: tls_arg(uri))
    end

    # HTTP::Client.get with the selected backend, yielding the response and
    # closing the client afterwards, as HTTP::Client.get(url) { } does.
    def self.get(url : String | URI, &)
      uri = url.is_a?(URI) ? url : URI.parse(url)
      HTTP::Client.get(uri, tls: tls_arg(uri)) do |response|
        yield response
      end
    end

    # HTTP::Client.post with the selected backend.
    def self.post(url : String | URI, *, headers : HTTP::Headers? = nil, body : HTTP::Client::BodyType = nil) : HTTP::Client::Response
      uri = url.is_a?(URI) ? url : URI.parse(url)
      HTTP::Client.post(uri, headers: headers, body: body, tls: tls_arg(uri))
    end

    # Whether *client* connects with TLS. The fork's HTTP::Client#tls?
    # is Beryl-typed and nil for an OpenSSL context, so it cannot answer
    # "is this HTTPS?" - #uses_tls? can.
    def self.using_tls?(client : HTTP::Client) : Bool
      {% if HTTP::Client.has_constant?("TLSClientContext") %}
        client.uses_tls?
      {% else %}
        !client.tls?.nil?
      {% end %}
    end

    # The selected-backend TLS context a client was created with, or nil
    # for a plain-HTTP client. On the fork an OpenSSL context lives in
    # #openssl_tls_context while #tls? only answers for Beryl.
    def self.context_of(client : HTTP::Client) : Context?
      {% if USE_BERYL %}
        client.tls?
      {% elsif HTTP::Client.has_constant?("TLSClientContext") %}
        client.openssl_tls_context
      {% else %}
        client.tls?
      {% end %}
    end

    # Wraps an established TCP socket in the selected backend's TLS client
    # socket (used by the proxy CONNECT tunnel in http_download).
    def self.wrap_tls_socket(io : IO, context : Context, hostname : String?) : IO
      {% if USE_BERYL %}
        Crystal::Beryl::TLS::Socket::Client.new(io, context: context, sync_close: true, hostname: hostname)
      {% else %}
        OpenSSL::SSL::Socket::Client.new(io, context: context, sync_close: true, hostname: hostname)
      {% end %}
    end

    # Whether *ex* is a TLS-layer error for the selected backend.
    def self.tls_error?(ex : Exception) : Bool
      {% if USE_BERYL %}
        ex.is_a?(Crystal::Beryl::Error) || ex.is_a?(Crystal::Beryl::TLS::ConnectionFailed)
      {% else %}
        ex.is_a?(OpenSSL::SSL::Error)
      {% end %}
    end

    # Whether *ex* is specifically a rejected certificate chain.
    def self.certificate_error?(ex : Exception) : Bool
      {% if USE_BERYL %}
        ex.is_a?(Crystal::Beryl::TLS::CertificateRejected) ||
          ex.as?(Crystal::Beryl::TLS::ConnectionFailed).try(&.tls_error).is_a?(Crystal::Beryl::TLS::CertificateRejected)
      {% else %}
        ex.is_a?(OpenSSL::SSL::Error)
      {% end %}
    end

    # The OpenSSL cipher-list string is only meaningful to libssl; Beryl
    # speaks TLS 1.3 and picks from its three IANA cipher suites. Map the
    # TLS 1.3 suite names onto Beryl's enum and leave its default when the
    # list names none of them.
    private def self.set_ciphers(context : Context, ciphers : String) : Nil
      {% if USE_BERYL %}
        suites = [] of Crystal::Beryl::TLS::CipherSuite
        ciphers.split(':').each do |name|
          case name.strip.upcase
          when "TLS_AES_128_GCM_SHA256"
            suites << Crystal::Beryl::TLS::CipherSuite::TLS_AES_128_GCM_SHA256
          when "TLS_CHACHA20_POLY1305_SHA256"
            suites << Crystal::Beryl::TLS::CipherSuite::TLS_CHACHA20_POLY1305_SHA256
          when "TLS_AES_256_GCM_SHA384"
            suites << Crystal::Beryl::TLS::CipherSuite::TLS_AES_256_GCM_SHA384
          end
        end
        context.list_of_cipher_suites = suites unless suites.empty?
      {% else %}
        context.ciphers = ciphers
      {% end %}
    end

    # X509_V_OK: the store verified the chain, so a handshake that failed
    # anyway did so outside certificate verification.
    X509_V_OK = 0

    # The reason CPython's ssl module prints for the rejected chain, asked
    # of libssl through a throwaway OpenSSL probe. Keeping this on libssl
    # for both backends makes the wording identical across TLS builds.
    def self.certificate_verify_reason(uri : URI) : String?
      host = uri.host
      return nil unless host

      context = OpenSSL::SSL::Context::Client.new
      ssl = LibSSL.ssl_new(context)
      return nil unless ssl

      tcp = TCPSocket.new(host, uri.port || 443)
      begin
        bio = OpenSSL::BIO.new(tcp)
        LibSSL.ssl_set_bio(ssl, bio.to_unsafe, bio.to_unsafe)
        LibSSL.ssl_ctrl(
          ssl,
          LibSSL::SSLCtrl::SET_TLSEXT_HOSTNAME,
          LibSSL::TLSExt::NAMETYPE_host_name,
          host.to_unsafe.as(Pointer(Void)),
        )
        if LibSSL.ssl_connect(ssl) != 1
          code = LibSSL.ssl_get_verify_result(ssl)
          return nil if code == X509_V_OK
          text = LibCrypto.x509_verify_cert_error_string(code)
          return text ? String.new(text) : nil
        end
        return nil if ::Socket::IPAddress.valid?(host)

        cert = LibSSL.ssl_get_peer_certificate(ssl)
        return nil unless cert

        result = OpenSSL::SSL::HostnameValidation.validate_hostname(host, cert)
        begin
          return nil if result == OpenSSL::SSL::HostnameValidation::Result::MatchFound
          "Hostname mismatch, certificate is not valid for '#{host}'."
        ensure
          LibCrypto.x509_free(cert)
        end
      ensure
        LibSSL.ssl_free(ssl)
        tcp.close rescue nil
      end
    rescue
      nil
    end
  end
end

lib LibSSL
  fun ssl_get_verify_result = SSL_get_verify_result(handle : SSL) : LibC::Long
end

lib LibCrypto
  fun x509_verify_cert_error_string = X509_verify_cert_error_string(code : LibC::Long) : UInt8*
end
