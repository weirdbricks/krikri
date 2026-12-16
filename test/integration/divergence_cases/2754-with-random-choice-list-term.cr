describe "divergence corpus" do
  it "replays 2754-with-random-choice-list-term" do
    expected, actual, report = divergence_transcripts(2754, "with-random-choice-list-term")
    assert_equal(expected, actual, report)
  end
end
