describe "divergence corpus" do
  it "replays 3677-mountpoint-shellout-rescue" do
    expected, actual, report = divergence_transcripts(3677, "mountpoint-shellout-rescue")
    assert_equal(expected, actual, report)
  end
end
