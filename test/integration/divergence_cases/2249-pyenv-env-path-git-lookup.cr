describe "divergence corpus" do
  it "replays 2249-pyenv-env-path-git-lookup" do
    expected, actual, report = divergence_transcripts(2249, "pyenv-env-path-git-lookup")
    assert_equal(expected, actual, report)
  end
end
