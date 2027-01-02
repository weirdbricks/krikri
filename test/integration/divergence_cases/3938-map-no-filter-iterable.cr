describe "divergence corpus" do
  it "replays 3938-map-no-filter-iterable" do
    expected, actual, report = divergence_transcripts(3938, "map-no-filter-iterable")
    assert_equal(expected, actual, report)
  end
end
