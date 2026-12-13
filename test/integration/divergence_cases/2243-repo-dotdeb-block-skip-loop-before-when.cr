describe "divergence corpus" do
  it "replays 2243-repo-dotdeb-block-skip-loop-before-when" do
    expected, actual, report = divergence_transcripts(2243, "repo-dotdeb-block-skip-loop-before-when")
    assert_equal(expected, actual, report)
  end
end
