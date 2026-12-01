describe "divergence corpus" do
  it "replays 2177-looped-include-item-fact-vars" do
    expected, actual, report = divergence_transcripts(2177, "looped-include-item-fact-vars")
    assert_equal(expected, actual, report)
  end
end
