describe "divergence corpus" do
  it "replays 2928-literal-is-test-operands" do
    expected, actual, report = divergence_transcripts(2928, "literal-is-test-operands")
    assert_equal(expected, actual, report)
  end
end
