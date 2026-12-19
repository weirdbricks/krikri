describe "divergence corpus" do
  it "replays 3108-flow-map-value-origin" do
    expected, actual, report = divergence_transcripts(3108, "flow-map-value-origin")
    assert_equal(expected, actual, report)
  end
end
