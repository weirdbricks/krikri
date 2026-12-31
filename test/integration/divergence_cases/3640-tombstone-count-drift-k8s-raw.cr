describe "divergence corpus" do
  it "replays 3640-tombstone-count-drift-k8s-raw" do
    expected, actual, report = divergence_transcripts(3640, "tombstone-count-drift-k8s-raw")
    assert_equal(expected, actual, report)
  end
end
