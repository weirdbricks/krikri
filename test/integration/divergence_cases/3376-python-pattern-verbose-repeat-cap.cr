describe "divergence corpus" do
  it "replays 3376-python-pattern-verbose-repeat-cap" do
    expected, actual, report = divergence_transcripts(3376, "python-pattern-verbose-repeat-cap")
    assert_equal(expected, actual, report)
  end
end
