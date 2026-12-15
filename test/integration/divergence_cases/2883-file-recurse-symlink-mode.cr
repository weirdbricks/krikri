describe "divergence corpus" do
  it "replays 2883-file-recurse-symlink-mode" do
    expected, actual, report = divergence_transcripts(2883, "file-recurse-symlink-mode")
    assert_equal(expected, actual, report)
  end
end
