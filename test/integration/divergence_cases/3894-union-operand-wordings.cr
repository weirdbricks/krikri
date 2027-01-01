describe "divergence corpus" do
  it "replays 3894-union-operand-wordings" do
    expected, actual, report = divergence_transcripts(3894, "union-operand-wordings")
    assert_equal(expected, actual, report)
  end
end
