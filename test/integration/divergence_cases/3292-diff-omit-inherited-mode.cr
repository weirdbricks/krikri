describe "divergence corpus" do
  it "replays 3292-diff-omit-inherited-mode" do
    expected, actual, report = divergence_transcripts(3292, "diff-omit-inherited-mode")
    assert_equal(expected, actual, report)
  end
end
