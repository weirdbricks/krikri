describe "divergence corpus" do
  it "replays 3188-git-ssh-batchmode" do
    expected, actual, report = divergence_transcripts(3188, "git-ssh-batchmode")
    assert_equal(expected, actual, report)
  end
end
