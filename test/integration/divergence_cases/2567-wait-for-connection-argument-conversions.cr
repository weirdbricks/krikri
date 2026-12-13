describe "divergence corpus" do
  it "replays 2567-wait-for-connection-argument-conversions" do
    expected, actual, report = divergence_transcripts(2567, "wait-for-connection-argument-conversions")
    assert_equal(expected, actual, report)
  end
end
