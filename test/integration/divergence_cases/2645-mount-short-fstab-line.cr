describe "divergence corpus" do
  it "replays 2645-mount-short-fstab-line" do
    expected, actual, report = divergence_transcripts(2645, "mount-short-fstab-line")
    assert_equal(expected, actual, report)
  end
end
