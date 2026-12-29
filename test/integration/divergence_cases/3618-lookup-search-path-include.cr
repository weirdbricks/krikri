describe "divergence corpus" do
  it "replays 3618-lookup-search-path-include" do
    expected, actual, report = divergence_transcripts(3618, "lookup-search-path-include")
    assert_equal(expected, actual, report)
  end
end
