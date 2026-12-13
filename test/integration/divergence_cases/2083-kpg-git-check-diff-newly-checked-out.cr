describe "divergence corpus" do
  it "replays 2083-kpg-git-check-diff-newly-checked-out" do
    expected, actual, report = divergence_transcripts(2083, "kpg-git-check-diff-newly-checked-out")
    assert_equal(expected, actual, report)
  end
end
