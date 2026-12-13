describe "divergence corpus" do
  it "replays 2075-pdns-looped-include-vars-fact-item" do
    expected, actual, report = divergence_transcripts(2075, "pdns-looped-include-vars-fact-item")
    assert_equal(expected, actual, report)
  end
end
