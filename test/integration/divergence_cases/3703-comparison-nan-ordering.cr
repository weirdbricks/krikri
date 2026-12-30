describe "divergence corpus" do
  it "replays 3703-comparison-nan-ordering" do
    expected, actual, report = divergence_transcripts(3703, "comparison-nan-ordering")
    assert_equal(expected, actual, report)
  end
end
