describe "divergence corpus" do
  it "replays 2480-pgvillage-keepalived-handler-include-loop-var" do
    expected, actual, report = divergence_transcripts(2480, "pgvillage-keepalived-handler-include-loop-var")
    assert_equal(expected, actual, report)
  end
end
