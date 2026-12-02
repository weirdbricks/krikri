describe "divergence corpus" do
  it "replays 2247-prometheus-exporter-null-loop-item" do
    expected, actual, report = divergence_transcripts(2247, "prometheus-exporter-null-loop-item")
    assert_equal(expected, actual, report)
  end
end
