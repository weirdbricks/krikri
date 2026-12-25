describe "divergence corpus" do
  it "replays 3376-python-pattern-error-positions" do
    expected, actual, report = divergence_transcripts(3376, "python-pattern-error-positions")
    assert_equal(expected, actual, report)
  end
end
