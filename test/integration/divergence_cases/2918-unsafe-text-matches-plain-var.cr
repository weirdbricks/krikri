describe "divergence corpus" do
  it "replays 2918-unsafe-text-matches-plain-var" do
    expected, actual, report = divergence_transcripts(2918, "unsafe-text-matches-plain-var")
    assert_equal(expected, actual, report)
  end
end
