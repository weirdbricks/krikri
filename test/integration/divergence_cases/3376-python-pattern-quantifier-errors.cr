describe "divergence corpus" do
  it "replays 3376-python-pattern-quantifier-errors" do
    expected, actual, report = divergence_transcripts(3376, "python-pattern-quantifier-errors")
    assert_equal(expected, actual, report)
  end
end
