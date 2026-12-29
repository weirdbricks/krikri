describe "divergence corpus" do
  it "replays 3618-filter-commonpath-nonsequence" do
    expected, actual, report = divergence_transcripts(3618, "filter-commonpath-nonsequence")
    assert_equal(expected, actual, report)
  end
end
