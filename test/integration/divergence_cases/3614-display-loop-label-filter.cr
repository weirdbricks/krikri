describe "divergence corpus" do
  it "replays 3614-display-loop-label-filter" do
    expected, actual, report = divergence_transcripts(3614, "display-loop-label-filter")
    assert_equal(expected, actual, report)
  end
end
