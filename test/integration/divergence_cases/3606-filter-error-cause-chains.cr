describe "divergence corpus" do
  it "replays 3606-filter-error-cause-chains" do
    expected, actual, report = divergence_transcripts(3606, "filter-error-cause-chains")
    assert_equal(expected, actual, report)
  end
end
