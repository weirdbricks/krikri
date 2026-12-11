describe "divergence corpus" do
  it "replays 2657-pause-registered-result-shape" do
    expected, actual, report = divergence_transcripts(2657, "pause-registered-result-shape")
    assert_equal(expected, actual, report)
  end
end
