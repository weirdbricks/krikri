describe "divergence corpus" do
  it "replays 2852-ini-value-literal-eval" do
    expected, actual, report = divergence_transcripts(2852, "ini-value-literal-eval")
    assert_equal(expected, actual, report)
  end
end
