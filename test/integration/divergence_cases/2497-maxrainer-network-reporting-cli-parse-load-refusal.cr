describe "divergence corpus" do
  it "replays 2497-maxrainer-network-reporting-cli-parse-load-refusal" do
    expected, actual, report = divergence_transcripts(2497, "maxrainer-network-reporting-cli-parse-load-refusal")
    assert_equal(expected, actual, report)
  end
end
