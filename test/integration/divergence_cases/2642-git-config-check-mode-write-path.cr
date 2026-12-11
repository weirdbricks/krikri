describe "divergence corpus" do
  it "replays 2642-git-config-check-mode-write-path" do
    expected, actual, report = divergence_transcripts(2642, "git-config-check-mode-write-path")
    assert_equal(expected, actual, report)
  end
end
