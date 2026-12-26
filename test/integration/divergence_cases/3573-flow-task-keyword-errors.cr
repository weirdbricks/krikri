describe "divergence corpus" do
  it "replays 3573-flow-task-keyword-errors" do
    expected, actual, report = divergence_transcripts(3573, "flow-task-keyword-errors")
    assert_equal(expected, actual, report)
  end
end
