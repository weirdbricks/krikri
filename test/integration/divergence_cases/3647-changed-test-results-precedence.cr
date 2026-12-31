describe "divergence corpus" do
  it "replays 3647-changed-test-results-precedence" do
    expected, actual, report = divergence_transcripts(3647, "changed-test-results-precedence")
    assert_equal(expected, actual, report)
  end
end
