describe "divergence corpus" do
  it "replays 3618-filter-ping-repr-4" do
    expected, actual, report = divergence_transcripts(3618, "filter-ping-repr-4")
    assert_equal(expected, actual, report)
  end
end
