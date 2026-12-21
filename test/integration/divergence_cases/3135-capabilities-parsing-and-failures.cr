describe "divergence corpus" do
  it "replays 3135-capabilities-parsing-and-failures" do
    expected, actual, report = divergence_transcripts(3135, "capabilities-parsing-and-failures")
    assert_equal(expected, actual, report)
  end
end
