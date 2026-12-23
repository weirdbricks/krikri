describe "divergence corpus" do
  it "replays 3274-looped-include-tasks-missing-file" do
    expected, actual, report = divergence_transcripts(3274, "looped-include-tasks-missing-file")
    assert_equal(expected, actual, report)
  end
end
