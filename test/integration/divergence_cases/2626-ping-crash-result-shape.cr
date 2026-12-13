describe "divergence corpus" do
  it "replays 2626-ping-crash-result-shape" do
    expected, actual, report = divergence_transcripts(2626, "ping-crash-result-shape")
    assert_equal(expected, actual, report)
  end
end
