describe "divergence corpus" do
  it "replays 2400-jenstimmerman-vaultwarden-webvault-version-quote" do
    expected, actual, report = divergence_transcripts(2400, "jenstimmerman-vaultwarden-webvault-version-quote")
    assert_equal(expected, actual, report)
  end
end
