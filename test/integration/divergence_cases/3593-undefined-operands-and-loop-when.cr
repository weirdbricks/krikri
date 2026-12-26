describe "divergence corpus" do
  it "replays 3593-undefined-operands-and-loop-when" do
    expected, actual, report = divergence_transcripts(3593, "undefined-operands-and-loop-when")
    assert_equal(expected, actual, report)
  end
end
