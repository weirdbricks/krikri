describe "divergence corpus" do
  it "replays 3083-laniakea-galaxy-tools-query-output" do
    expected, actual, report = divergence_transcripts(3083, "laniakea-galaxy-tools-query-output")
    assert_equal(expected, actual, report)
  end
end
