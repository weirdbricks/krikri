describe "divergence corpus" do
  it "replays 3768-filter-core-bigint-log-pow" do
    expected, actual, report = divergence_transcripts(3768, "filter-core-bigint-log-pow")
    assert_equal(expected, actual, report)
  end
end
