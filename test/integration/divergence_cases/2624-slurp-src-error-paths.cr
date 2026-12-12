describe "divergence corpus" do
  it "replays 2624-slurp-src-error-paths" do
    expected, actual, report = divergence_transcripts(2624, "slurp-src-error-paths")
    assert_equal(expected, actual, report)
  end
end
