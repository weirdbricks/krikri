describe "divergence corpus" do
  it "replays 3599-malformed-expressions" do
    expected, actual, report = divergence_transcripts(3599, "malformed-expressions")
    assert_equal(expected, actual, report)
  end
end
