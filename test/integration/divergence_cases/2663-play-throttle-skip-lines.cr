describe "divergence corpus" do
  it "replays 2663-play-throttle-skip-lines" do
    expected, actual, report = divergence_transcripts(2663, "play-throttle-skip-lines")
    assert_equal(expected, actual, report)
  end
end
