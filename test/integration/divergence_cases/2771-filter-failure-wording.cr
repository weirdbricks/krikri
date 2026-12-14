describe "divergence corpus" do
  it "replays 2771-filter-failure-wording" do
    expected, actual, report = divergence_transcripts(2771, "filter-failure-wording")
    assert_equal(expected, actual, report)
  end
end
