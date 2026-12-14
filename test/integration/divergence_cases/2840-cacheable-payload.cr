describe "divergence corpus" do
  it "replays 2840-cacheable-payload" do
    expected, actual, report = divergence_transcripts(2840, "cacheable-payload")
    assert_equal(expected, actual, report)
  end
end
