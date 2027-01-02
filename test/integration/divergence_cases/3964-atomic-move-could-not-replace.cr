describe "divergence corpus" do
  it "replays 3964-atomic-move-could-not-replace" do
    expected, actual, report = divergence_transcripts(3964, "atomic-move-could-not-replace")
    assert_equal(expected, actual, report)
  end
end
