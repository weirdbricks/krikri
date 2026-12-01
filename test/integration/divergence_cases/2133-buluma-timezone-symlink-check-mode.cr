describe "divergence corpus" do
  it "replays 2133-buluma-timezone-symlink-check-mode" do
    expected, actual, report = divergence_transcripts(2133, "buluma-timezone-symlink-check-mode")
    assert_equal(expected, actual, report)
  end
end
