describe "divergence corpus" do
  it "replays 2345-volker-raschek-git-dict-list-term" do
    expected, actual, report = divergence_transcripts(2345, "volker-raschek-git-dict-list-term")
    assert_equal(expected, actual, report)
  end
end
