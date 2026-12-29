describe "divergence corpus" do
  it "replays 3618-filter-regex-replace-count-types" do
    expected, actual, report = divergence_transcripts(3618, "filter-regex-replace-count-types")
    assert_equal(expected, actual, report)
  end
end
