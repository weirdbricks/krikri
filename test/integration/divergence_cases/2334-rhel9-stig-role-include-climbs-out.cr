describe "divergence corpus" do
  it "replays 2334-rhel9-stig-role-include-climbs-out" do
    expected, actual, report = divergence_transcripts(2334, "rhel9-stig-role-include-climbs-out")
    assert_equal(expected, actual, report)
  end
end
