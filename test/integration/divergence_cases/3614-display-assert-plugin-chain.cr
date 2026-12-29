describe "divergence corpus" do
  it "replays 3614-display-assert-plugin-chain" do
    expected, actual, report = divergence_transcripts(3614, "display-assert-plugin-chain")
    assert_equal(expected, actual, report)
  end
end
