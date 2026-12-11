describe "divergence corpus" do
  it "replays 2633-meta-handler-actions" do
    expected, actual, report = divergence_transcripts(2633, "meta-handler-actions")
    assert_equal(expected, actual, report)
  end
end
