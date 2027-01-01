describe "divergence corpus" do
  it "replays 3882-sum-bool-start-type" do
    expected, actual, report = divergence_transcripts(3882, "sum-bool-start-type")
    assert_equal(expected, actual, report)
  end
end
