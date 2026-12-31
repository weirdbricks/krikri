describe "divergence corpus" do
  it "replays 3711-read-paths-parse-fallback" do
    expected, actual, report = divergence_transcripts(3711, "read-paths-parse-fallback")
    assert_equal(expected, actual, report)
  end
end
