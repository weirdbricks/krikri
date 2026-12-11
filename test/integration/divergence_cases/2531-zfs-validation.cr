describe "divergence corpus" do
  it "replays 2531-zfs-validation" do
    expected, actual, report = divergence_transcripts(2531, "zfs-validation")
    assert_equal(expected, actual, report)
  end
end
