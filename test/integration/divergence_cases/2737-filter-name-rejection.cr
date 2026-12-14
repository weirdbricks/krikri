describe "divergence corpus" do
  it "replays 2737-filter-name-rejection" do
    expected, actual, report = divergence_transcripts(2737, "filter-name-rejection")
    assert_equal(expected, actual, report)
  end
end
