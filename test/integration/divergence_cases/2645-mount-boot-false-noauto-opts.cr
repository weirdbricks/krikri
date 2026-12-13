describe "divergence corpus" do
  it "replays 2645-mount-boot-false-noauto-opts" do
    expected, actual, report = divergence_transcripts(2645, "mount-boot-false-noauto-opts")
    assert_equal(expected, actual, report)
  end
end
