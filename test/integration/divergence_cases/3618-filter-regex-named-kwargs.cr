describe "divergence corpus" do
  it "replays 3618-filter-regex-named-kwargs" do
    expected, actual, report = divergence_transcripts(3618, "filter-regex-named-kwargs")
    assert_equal(expected, actual, report)
  end
end
