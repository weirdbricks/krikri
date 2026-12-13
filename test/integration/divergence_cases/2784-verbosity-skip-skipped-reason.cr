describe "divergence corpus" do
  it "replays 2784-verbosity-skip-skipped-reason" do
    expected, actual, report = divergence_transcripts(2784, "verbosity-skip-skipped-reason")
    assert_equal(expected, actual, report)
  end
end
