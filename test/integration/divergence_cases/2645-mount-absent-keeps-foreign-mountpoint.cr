describe "divergence corpus" do
  it "replays 2645-mount-absent-keeps-foreign-mountpoint" do
    expected, actual, report = divergence_transcripts(2645, "mount-absent-keeps-foreign-mountpoint")
    assert_equal(expected, actual, report)
  end
end
