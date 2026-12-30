describe "divergence corpus" do
  it "replays 3700-read-paths-with-scope-skips-truthiness" do
    expected, actual, report = divergence_transcripts(3700, "read-paths-with-scope-skips-truthiness")
    assert_equal(expected, actual, report)
  end
end
