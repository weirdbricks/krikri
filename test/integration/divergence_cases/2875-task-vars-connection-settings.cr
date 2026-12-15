describe "divergence corpus" do
  it "replays 2875-task-vars-connection-settings" do
    expected, actual, report = divergence_transcripts(2875, "task-vars-connection-settings")
    assert_equal(expected, actual, report)
  end
end
