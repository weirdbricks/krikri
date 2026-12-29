describe "divergence corpus" do
  it "replays 3616-alias-chain" do
    expected, actual, report = divergence_transcripts(3616, "alias-chain")
    assert_equal(expected, actual, report)
  end
end
