describe "divergence corpus" do
  it "replays 3618-lookup-tuple-terms" do
    expected, actual, report = divergence_transcripts(3618, "lookup-tuple-terms")
    assert_equal(expected, actual, report)
  end
end
