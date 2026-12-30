describe "divergence corpus" do
  it "replays 3764-shuffle-bool-seed" do
    expected, actual, report = divergence_transcripts(3764, "shuffle-bool-seed")
    assert_equal(expected, actual, report)
  end
end
