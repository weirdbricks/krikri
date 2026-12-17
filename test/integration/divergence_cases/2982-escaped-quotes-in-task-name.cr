describe "divergence corpus" do
  it "replays 2982-escaped-quotes-in-task-name" do
    expected, actual, report = divergence_transcripts(2982, "escaped-quotes-in-task-name")
    assert_equal(expected, actual, report)
  end
end
