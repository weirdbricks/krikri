describe "divergence corpus" do
  it "replays 2335-rhel9-stig-include-parent-ascend" do
    expected, actual, report = divergence_transcripts(2335, "rhel9-stig-include-parent-ascend")
    assert_equal(expected, actual, report)
  end
end
