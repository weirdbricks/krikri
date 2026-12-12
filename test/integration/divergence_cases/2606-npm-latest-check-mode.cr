describe "divergence corpus" do
  it "replays 2606-npm-latest-check-mode" do
    expected, actual, report = divergence_transcripts(2606, "npm-latest-check-mode")
    assert_equal(expected, actual, report)
  end
end
