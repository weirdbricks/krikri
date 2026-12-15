describe "divergence corpus" do
  it "replays 2908-unsafe-task-argument-literal" do
    expected, actual, report = divergence_transcripts(2908, "unsafe-task-argument-literal")
    assert_equal(expected, actual, report)
  end
end
