describe "divergence corpus" do
  it "replays 2283-icinga2-agent-nested-default-leaves" do
    expected, actual, report = divergence_transcripts(2283, "icinga2-agent-nested-default-leaves")
    assert_equal(expected, actual, report)
  end
end
