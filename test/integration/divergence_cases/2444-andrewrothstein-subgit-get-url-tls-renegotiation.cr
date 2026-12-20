require "../../../src/krikri/plugin_helpers/tls_backend"

describe "divergence corpus" do
  it "replays 2444-andrewrothstein-subgit-get-url-tls-renegotiation" do
    # subgit.com answers with a TLS 1.2 HelloRequest (server-requested
    # renegotiation), which OpenSSL handles. The Crimson Knight fork's
    # default Beryl backend speaks TLS 1.3 only and cannot negotiate with
    # that endpoint, so this replay only applies to an OpenSSL build.
    if Krikri::TLSBackend::USE_BERYL
      skip("subgit.com requires TLS 1.2 renegotiation; the fork's Beryl backend speaks TLS 1.3 only (build with -Duse_openssl)")
    end
    expected, actual, report = divergence_transcripts(2444, "andrewrothstein-subgit-get-url-tls-renegotiation")
    if Krikri::DivergenceTranscript.beryl_tls13_refusal?(actual)
      skip("the engine binary under test is a Beryl (TLS 1.3-only) build; subgit.com requires TLS 1.2 renegotiation (build with -Duse_openssl)")
    end
    assert_equal(expected, actual, report)
  end
end
