describe "divergence corpus" do
  it "replays 2394-ansibleguy-linux-users-nested-groups-when" do
    expected, actual, report = divergence_transcripts(2394, "ansibleguy-linux-users-nested-groups-when")
    assert_equal(expected, actual, report)
  end
end
