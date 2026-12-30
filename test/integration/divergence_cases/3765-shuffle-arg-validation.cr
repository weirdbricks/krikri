describe "divergence corpus" do
  it "replays 3765-shuffle-arg-validation" do
    expected, actual, report = divergence_transcripts(3765, "shuffle-arg-validation")
    assert_equal(expected, actual, report)
  end
end
