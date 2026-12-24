describe "divergence corpus" do
  it "replays 3476-filter-failure-name-wording" do
    expected, actual, report = divergence_transcripts(3476, "filter-failure-name-wording")
    assert_equal(expected, actual, report)
  end
end
