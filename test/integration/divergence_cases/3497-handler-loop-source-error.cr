describe "divergence corpus" do
  it "replays 3497-handler-loop-source-error" do
    expected, actual, report = divergence_transcripts(3497, "handler-loop-source-error")
    assert_equal(expected, actual, report)
  end
end
