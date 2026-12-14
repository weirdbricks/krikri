describe "divergence corpus" do
  it "replays 2728-ini-line-validation" do
    expected, actual, report = divergence_transcripts(2728, "ini-line-validation")
    assert_equal(expected, actual, report)
  end
end
