describe "divergence corpus" do
  it "replays 3497-handler-loop-sources" do
    expected, actual, report = divergence_transcripts(3497, "handler-loop-sources")
    assert_equal(expected, actual, report)
  end
end
