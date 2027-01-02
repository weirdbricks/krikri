describe "divergence corpus" do
  it "replays 3967-atomic-move-symlink-dest-mode" do
    expected, actual, report = divergence_transcripts(3967, "atomic-move-symlink-dest-mode")
    assert_equal(expected, actual, report)
  end
end
