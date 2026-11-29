describe "divergence corpus" do
  it "replays 2050-kpg-copy-check-diff-empty-content" do
    expected, actual, report = divergence_transcripts(2050, "kpg-copy-check-diff-empty-content")
    assert_equal(expected, actual, report)
  end
end
