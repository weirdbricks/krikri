describe "divergence corpus" do
  it "replays 2642-git-config-git-missing" do
    expected, actual, report = divergence_transcripts(2642, "git-config-git-missing")
    assert_equal(expected, actual, report)
  end
end
