describe "divergence corpus" do
  it "replays 3890-shuffle-unhashable-seed" do
    expected, actual, report = divergence_transcripts(3890, "shuffle-unhashable-seed")
    assert_equal(expected, actual, report)
  end
end
