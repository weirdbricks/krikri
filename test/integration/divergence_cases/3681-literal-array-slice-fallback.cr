describe "divergence corpus" do
  it "replays 3681-literal-array-slice-fallback" do
    expected, actual, report = divergence_transcripts(3681, "literal-array-slice-fallback")
    assert_equal(expected, actual, report)
  end
end
