describe "divergence corpus" do
  it "replays 3791-atomic-move-exdev-symlink" do
    expected, actual, report = divergence_transcripts(3791, "atomic-move-exdev-symlink")
    assert_equal(expected, actual, report)
  end
end
