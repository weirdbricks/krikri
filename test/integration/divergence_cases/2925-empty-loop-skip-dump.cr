describe "divergence corpus" do
  it "replays 2925-empty-loop-skip-dump" do
    expected, actual, report = divergence_transcripts(2925, "empty-loop-skip-dump")
    assert_equal(expected, actual, report)
  end
end
