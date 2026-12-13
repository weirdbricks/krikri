describe "divergence corpus" do
  it "replays 2647-replace-symlink-target" do
    expected, actual, report = divergence_transcripts(2647, "replace-symlink-target")
    assert_equal(expected, actual, report)
  end
end
