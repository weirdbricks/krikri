describe "divergence corpus" do
  it "replays 2611-cron-result-and-bytes" do
    expected, actual, report = divergence_transcripts(2611, "cron-result-and-bytes")
    assert_equal(expected, actual, report)
  end
end
