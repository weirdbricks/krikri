describe "divergence corpus" do
  it "replays 2261-bitintheskud-ecs-agent-iptables-binary" do
    expected, actual, report = divergence_transcripts(2261, "bitintheskud-ecs-agent-iptables-binary")
    assert_equal(expected, actual, report)
  end
end
