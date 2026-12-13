describe "divergence corpus" do
  it "replays 2084-kpg-git-bare-depth-warm-rerun" do
    expected, actual, report = divergence_transcripts(2084, "kpg-git-bare-depth-warm-rerun")
    assert_equal(expected, actual, report)
  end
end
