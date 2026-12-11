describe "divergence corpus" do
  it "replays 2633-meta-handler-flush-handlers" do
    expected, actual, report = divergence_transcripts(2633, "meta-handler-flush-handlers")
    assert_equal(expected, actual, report)
  end
end
