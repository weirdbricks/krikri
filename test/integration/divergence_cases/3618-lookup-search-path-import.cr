describe "divergence corpus" do
  it "replays 3618-lookup-search-path-import" do
    expected, actual, report = divergence_transcripts(3618, "lookup-search-path-import")
    assert_equal(expected, actual, report)
  end
end
