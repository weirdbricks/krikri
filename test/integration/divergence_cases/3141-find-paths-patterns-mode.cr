describe "divergence corpus" do
  it "replays 3141-find-paths-patterns-mode" do
    expected, actual, report = divergence_transcripts(3141, "find-paths-patterns-mode")
    assert_equal(expected, actual, report)
  end
end
