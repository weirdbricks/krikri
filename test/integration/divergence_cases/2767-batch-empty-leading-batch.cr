describe "divergence corpus" do
  it "replays 2767-batch-empty-leading-batch" do
    expected, actual, report = divergence_transcripts(2767, "batch-empty-leading-batch")
    assert_equal(expected, actual, report)
  end
end
