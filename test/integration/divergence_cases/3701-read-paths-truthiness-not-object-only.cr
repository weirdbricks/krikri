describe "divergence corpus" do
  it "replays 3701-read-paths-truthiness-not-object-only" do
    expected, actual, report = divergence_transcripts(3701, "read-paths-truthiness-not-object-only")
    assert_equal(expected, actual, report)
  end
end
