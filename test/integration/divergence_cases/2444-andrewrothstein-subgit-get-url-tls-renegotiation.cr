describe "divergence corpus" do
  it "replays 2444-andrewrothstein-subgit-get-url-tls-renegotiation" do
    expected, actual, report = divergence_transcripts(2444, "andrewrothstein-subgit-get-url-tls-renegotiation")
    assert_equal(expected, actual, report)
  end
end
