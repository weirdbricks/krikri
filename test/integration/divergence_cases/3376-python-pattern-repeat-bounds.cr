describe "divergence corpus" do
  it "replays 3376-python-pattern-repeat-bounds" do
    expected, actual, report = divergence_transcripts(3376, "python-pattern-repeat-bounds")
    assert_equal(expected, actual, report)
  end
end
