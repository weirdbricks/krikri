describe "divergence corpus" do
  it "replays 2498-mikroways-workstation-reset-connection-role-when" do
    expected, actual, report = divergence_transcripts(2498, "mikroways-workstation-reset-connection-role-when")
    assert_equal(expected, actual, report)
  end
end
