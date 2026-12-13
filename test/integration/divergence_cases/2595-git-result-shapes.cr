describe "divergence corpus" do
  it "replays 2595-git-result-shapes" do
    expected, actual, report = divergence_transcripts(2595, "git-result-shapes")
    assert_equal(expected, actual, report)
  end
end
