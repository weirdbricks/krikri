describe "divergence corpus" do
  it "replays 2595-git-slash-branch" do
    expected, actual, report = divergence_transcripts(2595, "git-slash-branch")
    assert_equal(expected, actual, report)
  end
end
