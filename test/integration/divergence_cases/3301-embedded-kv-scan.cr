describe "divergence corpus" do
  it "replays 3301-embedded-kv-scan" do
    expected, actual, report = divergence_transcripts(3301, "embedded-kv-scan")
    assert_equal(expected, actual, report)
  end
end
