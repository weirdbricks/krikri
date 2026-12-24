describe "divergence corpus" do
  it "replays 3310-ternary-else-env-origin" do
    expected, actual, report = divergence_transcripts(3310, "ternary-else-env-origin")
    assert_equal(expected, actual, report)
  end
end
