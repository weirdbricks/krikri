describe "divergence corpus" do
  it "replays 2002-first-found-later-candidate-fact-read" do
    expected, actual, report = divergence_transcripts(2002, "first-found-later-candidate-fact-read")
    assert_equal(expected, actual, report)
  end
end
