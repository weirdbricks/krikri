describe "divergence corpus" do
  it "replays 2094-os-openstacksdk-pip-packaging-gate" do
    expected, actual, report = divergence_transcripts(2094, "os-openstacksdk-pip-packaging-gate")
    assert_equal(expected, actual, report)
  end
end
