describe "divergence corpus" do
  it "replays 3549-version-compare-operand-types" do
    expected, actual, report = divergence_transcripts(3549, "version-compare-operand-types")
    assert_equal(expected, actual, report)
  end
end
