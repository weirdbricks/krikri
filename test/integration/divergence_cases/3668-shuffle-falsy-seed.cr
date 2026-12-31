describe "divergence corpus" do
  it "replays 3668-shuffle-falsy-seed" do
    expected, actual, report = divergence_transcripts(3668, "shuffle-falsy-seed")
    assert_equal(expected, actual, report)
  end
end
