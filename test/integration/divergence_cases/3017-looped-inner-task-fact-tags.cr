describe "divergence corpus" do
  it "replays 3017-looped-inner-task-fact-tags" do
    expected, actual, report = divergence_transcripts(3017, "looped-inner-task-fact-tags")
    assert_equal(expected, actual, report)
  end
end
