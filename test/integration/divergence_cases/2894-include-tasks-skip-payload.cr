describe "divergence corpus" do
  it "replays 2894-include-tasks-skip-payload" do
    expected, actual, report = divergence_transcripts(2894, "include-tasks-skip-payload")
    assert_equal(expected, actual, report)
  end
end
