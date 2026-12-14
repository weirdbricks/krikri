describe "divergence corpus" do
  it "replays 2729-sort-filter" do
    expected, actual, report = divergence_transcripts(2729, "sort-filter")
    assert_equal(expected, actual, report)
  end
end
