describe "divergence corpus" do
  it "replays 2927-skipped-block-child-task-path" do
    expected, actual, report = divergence_transcripts(2927, "skipped-block-child-task-path")
    assert_equal(expected, actual, report)
  end
end
