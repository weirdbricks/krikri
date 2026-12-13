describe "divergence corpus" do
  it "replays 2005-ajsalminen-hosts-nested-default-fact-forward" do
    expected, actual, report = divergence_transcripts(2005, "ajsalminen-hosts-nested-default-fact-forward")
    assert_equal(expected, actual, report)
  end
end
