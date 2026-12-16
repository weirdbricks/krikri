describe "divergence corpus" do
  it "replays 2936-assert-uncompilable-item-fact-warning" do
    expected, actual, report = divergence_transcripts(2936, "assert-uncompilable-item-fact-warning")
    assert_equal(expected, actual, report)
  end
end
