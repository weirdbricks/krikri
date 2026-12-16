describe "divergence corpus" do
  it "replays 2922-task-name-list" do
    expected, actual, report = divergence_transcripts(2922, "task-name-list")
    assert_equal(expected, actual, report)
  end
end
