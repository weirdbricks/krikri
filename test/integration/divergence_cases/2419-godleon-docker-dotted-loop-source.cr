describe "divergence corpus" do
  it "replays 2419-godleon-docker-dotted-loop-source" do
    expected, actual, report = divergence_transcripts(2419, "godleon-docker-dotted-loop-source")
    assert_equal(expected, actual, report)
  end
end
