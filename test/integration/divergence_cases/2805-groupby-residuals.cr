describe "divergence corpus" do
  it "replays 2805-groupby-residuals" do
    expected, actual, report = divergence_transcripts(2805, "groupby-residuals")
    assert_equal(expected, actual, report)
  end
end
