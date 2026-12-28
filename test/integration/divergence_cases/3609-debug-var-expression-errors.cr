describe "divergence corpus" do
  it "replays 3609-debug-var-expression-errors" do
    expected, actual, report = divergence_transcripts(3609, "debug-var-expression-errors")
    assert_equal(expected, actual, report)
  end
end
