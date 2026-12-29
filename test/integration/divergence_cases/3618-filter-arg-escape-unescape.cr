describe "divergence corpus" do
  it "replays 3618-filter-arg-escape-unescape" do
    expected, actual, report = divergence_transcripts(3618, "filter-arg-escape-unescape")
    assert_equal(expected, actual, report)
  end
end
