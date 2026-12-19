require "../../src/krikri/plugin_helpers/http_download"
require "../../src/krikri/plugin_helpers/tls_backend"
require "../minitest_helper"

# Real get_url/unarchive/deb822_repository fetch through urllib, whose
# ssl.create_default_context() leaves server-requested renegotiation enabled.
# Crystal's own client context sets SSL_OP_NO_RENEGOTIATION, and a server that
# asks for a renegotiation with a HelloRequest - subgit.com's Apache/mod_ssl
# does, on every connection - then gets a fatal alert from the client instead
# of the response. Issue #2444: real ansible downloaded the role's
# subgit-3.3.18.zip while krikri's get_url tore the connection down and failed
# the task. Both contexts HTTPDownload makes - the direct one #build_client
# returns, and the CONNECT tunnel's own - clear the option through
# #allow_server_renegotiation.
describe "HTTPDownload TLS context" do
  it "leaves server-requested renegotiation enabled, as urllib's context does" do
    options = Krikri::PluginHelpers::HTTPDownload::Options.new
    client = Krikri::PluginHelpers::HTTPDownload.build_client(
      URI.parse("https://subgit.com/download/subgit-3.3.18.zip"), options)

    tls = Krikri::TLSBackend.context_of(client)
    flunk "an https client has no TLS context to inspect" unless tls
    {% if !Krikri::TLSBackend::USE_BERYL %}
      (tls.options.value & OpenSSL::SSL::Options::NO_RENEGOTIATION.value).must_equal(0_u64)
    {% end %}
  end
end
