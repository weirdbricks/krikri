describe "divergence corpus" do
  it "replays 2841-cacheable-layers" do
    expected, actual, report = divergence_transcripts(2841, "cacheable-layers")
    assert_equal(expected, actual, report)
  end
end
