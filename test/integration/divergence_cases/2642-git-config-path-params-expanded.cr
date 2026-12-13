describe "divergence corpus" do
  it "replays 2642-git-config-path-params-expanded" do
    expected, actual, report = divergence_transcripts(2642, "git-config-path-params-expanded")
    assert_equal(expected, actual, report)
  end
end
