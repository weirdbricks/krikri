describe "divergence corpus" do
  it "replays 2808-task-arg-block-tags" do
    expected, actual, report = divergence_transcripts(2808, "task-arg-block-tags")
    assert_equal(expected, actual, report)
  end
end
