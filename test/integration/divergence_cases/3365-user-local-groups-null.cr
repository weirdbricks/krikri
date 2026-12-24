describe "divergence corpus" do
  it "replays 3365-user-local-groups-null" do
    expected, actual, report = divergence_transcripts(3365, "user-local-groups-null")
    assert_equal(expected, actual, report)
  end
end
