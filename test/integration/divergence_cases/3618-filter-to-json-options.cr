describe "divergence corpus" do
  it "replays 3618-filter-to-json-options" do
    expected, actual, report = divergence_transcripts(3618, "filter-to-json-options")
    assert_equal(expected, actual, report)
  end
end
