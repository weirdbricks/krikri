describe "divergence corpus" do
  it "replays 3968-crypto-write-file-symlink-dest" do
    expected, actual, report = divergence_transcripts(3968, "crypto-write-file-symlink-dest")
    assert_equal(expected, actual, report)
  end
end
