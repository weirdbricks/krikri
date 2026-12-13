describe "divergence corpus" do
  it "replays 2684-failed-first-task-interpreter-discovery" do
    expected, actual, report = divergence_transcripts(2684, "failed-first-task-interpreter-discovery")
    assert_equal(expected, actual, report)
  end
end
