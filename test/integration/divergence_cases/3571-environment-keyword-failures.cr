describe "divergence corpus" do
  it "replays 3571-environment-keyword-failures" do
    expected, actual, report = divergence_transcripts(3571, "environment-keyword-failures")
    assert_equal(expected, actual, report)
  end
end
