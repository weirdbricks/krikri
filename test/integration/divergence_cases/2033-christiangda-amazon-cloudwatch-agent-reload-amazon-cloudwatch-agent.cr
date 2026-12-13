describe "divergence corpus" do
  it "replays 2033-christiangda-amazon-cloudwatch-agent-reload-amazon-cloudwatch-agent" do
    expected, actual, report = divergence_transcripts(2033, "christiangda-amazon-cloudwatch-agent-reload-amazon-cloudwatch-agent")
    assert_equal(expected, actual, report)
  end
end
