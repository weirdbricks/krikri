describe "divergence corpus" do
  it "replays 2791-legacy-namespace" do
    expected, actual, report = divergence_transcripts(2791, "legacy-namespace")
    assert_equal(expected, actual, report)
  end
end
