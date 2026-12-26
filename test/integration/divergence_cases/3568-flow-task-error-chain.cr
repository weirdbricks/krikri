describe "divergence corpus" do
  it "replays 3568-flow-task-error-chain" do
    expected, actual, report = divergence_transcripts(3568, "flow-task-error-chain")
    assert_equal(expected, actual, report)
  end
end
