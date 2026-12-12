describe "divergence corpus" do
  it "replays 2618-lvg-existing-vg-probes" do
    expected, actual, report = divergence_transcripts(2618, "lvg-existing-vg-probes")
    assert_equal(expected, actual, report)
  end
end
