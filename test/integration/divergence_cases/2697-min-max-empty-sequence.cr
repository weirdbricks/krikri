describe "divergence corpus" do
  it "replays 2697-min-max-empty-sequence" do
    expected, actual, report = divergence_transcripts(2697, "min-max-empty-sequence")
    assert_equal(expected, actual, report)
  end
end
