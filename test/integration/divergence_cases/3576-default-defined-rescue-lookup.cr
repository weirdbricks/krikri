describe "divergence corpus" do
  it "replays 3576-default-defined-rescue-lookup" do
    expected, actual, report = divergence_transcripts(3576, "default-defined-rescue-lookup")
    assert_equal(expected, actual, report)
  end
end
