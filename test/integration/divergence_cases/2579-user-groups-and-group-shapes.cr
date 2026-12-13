describe "divergence corpus" do
  it "replays 2579-user-groups-and-group-shapes" do
    expected, actual, report = divergence_transcripts(2579, "user-groups-and-group-shapes")
    assert_equal(expected, actual, report)
  end
end
