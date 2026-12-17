describe "divergence corpus" do
  it "replays 3012-homebrew-version-sort" do
    expected, actual, report = divergence_transcripts(3012, "homebrew-version-sort")
    assert_equal(expected, actual, report)
  end
end
