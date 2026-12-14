describe "divergence corpus" do
  it "replays 2731-filter-plugin-failure-wrappers" do
    expected, actual, report = divergence_transcripts(2731, "filter-plugin-failure-wrappers")
    assert_equal(expected, actual, report)
  end
end
