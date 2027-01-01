describe "divergence corpus" do
  it "replays 3896-log-bigint-rounding" do
    expected, actual, report = divergence_transcripts(3896, "log-bigint-rounding")
    assert_equal(expected, actual, report)
  end
end
