describe "divergence corpus" do
  it "replays 2127-ableton-prometheus-node-exporter-notify-fact-deprecation" do
    expected, actual, report = divergence_transcripts(2127, "ableton-prometheus-node-exporter-notify-fact-deprecation")
    assert_equal(expected, actual, report)
  end
end
