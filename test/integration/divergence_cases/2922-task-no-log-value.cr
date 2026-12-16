describe "divergence corpus" do
  it "replays 2922-task-no-log-value" do
    expected, actual, report = divergence_transcripts(2922, "task-no-log-value")
    assert_equal(expected, actual, report)
  end
end
