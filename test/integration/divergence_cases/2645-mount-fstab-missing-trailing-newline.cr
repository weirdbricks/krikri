describe "divergence corpus" do
  it "replays 2645-mount-fstab-missing-trailing-newline" do
    expected, actual, report = divergence_transcripts(2645, "mount-fstab-missing-trailing-newline")
    assert_equal(expected, actual, report)
  end
end
