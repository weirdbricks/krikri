describe "divergence corpus" do
  it "replays 3489-task-timeout-zero-negative" do
    expected, actual, report = divergence_transcripts(3489, "task-timeout-zero-negative")
    assert_equal(expected, actual, report)
  end
end
