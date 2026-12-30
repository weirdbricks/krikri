describe "divergence corpus" do
  it "replays 3688-expandvars-unterminated-brace" do
    expected, actual, report = divergence_transcripts(3688, "expandvars-unterminated-brace")
    assert_equal(expected, actual, report)
  end
end
