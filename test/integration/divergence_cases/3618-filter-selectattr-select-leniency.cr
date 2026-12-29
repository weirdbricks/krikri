describe "divergence corpus" do
  it "replays 3618-filter-selectattr-select-leniency" do
    expected, actual, report = divergence_transcripts(3618, "filter-selectattr-select-leniency")
    assert_equal(expected, actual, report)
  end
end
