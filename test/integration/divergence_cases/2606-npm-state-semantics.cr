describe "divergence corpus" do
  it "replays 2606-npm-state-semantics" do
    expected, actual, report = divergence_transcripts(2606, "npm-state-semantics")
    assert_equal(expected, actual, report)
  end
end
