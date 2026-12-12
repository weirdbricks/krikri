describe "divergence corpus" do
  it "replays 2591-mount-facts-fstab-entry-shape" do
    expected, actual, report = divergence_transcripts(2591, "mount-facts-fstab-entry-shape")
    assert_equal(expected, actual, report)
  end
end
