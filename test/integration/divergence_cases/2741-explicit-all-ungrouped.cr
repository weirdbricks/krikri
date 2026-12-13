describe "divergence corpus" do
  it "replays 2741-explicit-all-ungrouped" do
    expected, actual, report = divergence_transcripts(2741, "explicit-all-ungrouped")
    assert_equal(expected, actual, report)
  end
end
