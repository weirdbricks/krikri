describe "divergence corpus" do
  it "replays 3614-display-diff-shapes" do
    expected, actual, report = divergence_transcripts(3614, "display-diff-shapes")
    assert_equal(expected, actual, report)
  end
end
