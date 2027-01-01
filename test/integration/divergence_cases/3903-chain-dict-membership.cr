describe "divergence corpus" do
  it "replays 3903-chain-dict-membership" do
    expected, actual, report = divergence_transcripts(3903, "chain-dict-membership")
    assert_equal(expected, actual, report)
  end
end
