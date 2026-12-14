describe "divergence corpus" do
  it "replays 2785-debug-var-expression-wrappers" do
    expected, actual, report = divergence_transcripts(2785, "debug-var-expression-wrappers")
    assert_equal(expected, actual, report)
  end
end
