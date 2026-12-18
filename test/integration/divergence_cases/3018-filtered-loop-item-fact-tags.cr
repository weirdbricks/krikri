describe "divergence corpus" do
  it "replays 3018-filtered-loop-item-fact-tags" do
    expected, actual, report = divergence_transcripts(3018, "filtered-loop-item-fact-tags")
    assert_equal(expected, actual, report)
  end
end
