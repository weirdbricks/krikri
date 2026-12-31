describe "divergence corpus" do
  it "replays 3778-include-vars-vars-prefixed" do
    expected, actual, report = divergence_transcripts(3778, "include-vars-vars-prefixed")
    assert_equal(expected, actual, report)
  end
end
