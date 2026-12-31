describe "divergence corpus" do
  it "replays 3676-omit-filter-nonexistent" do
    expected, actual, report = divergence_transcripts(3676, "omit-filter-nonexistent")
    assert_equal(expected, actual, report)
  end
end
