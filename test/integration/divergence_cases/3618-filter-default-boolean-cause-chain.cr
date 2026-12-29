describe "divergence corpus" do
  it "replays 3618-filter-default-boolean-cause-chain" do
    expected, actual, report = divergence_transcripts(3618, "filter-default-boolean-cause-chain")
    assert_equal(expected, actual, report)
  end
end
