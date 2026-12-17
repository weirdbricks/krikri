describe "divergence corpus" do
  it "replays 2993-loop-item-result-before-next-async" do
    expected, actual, report = divergence_transcripts(2993, "loop-item-result-before-next-async")
    assert_equal(expected, actual, report)
  end
end
