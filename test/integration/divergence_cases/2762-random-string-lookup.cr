describe "divergence corpus" do
  it "replays 2762-random-string-lookup" do
    expected, actual, report = divergence_transcripts(2762, "random-string-lookup")
    assert_equal(expected, actual, report)
  end
end
