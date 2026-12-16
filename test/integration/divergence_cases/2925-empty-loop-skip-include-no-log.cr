describe "divergence corpus" do
  it "replays 2925-empty-loop-skip-include-no-log" do
    expected, actual, report = divergence_transcripts(2925, "empty-loop-skip-include-no-log")
    assert_equal(expected, actual, report)
  end
end
