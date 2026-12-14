describe "divergence corpus" do
  it "replays 2823-constructed-groups-list" do
    expected, actual, report = divergence_transcripts(2823, "constructed-groups-list")
    assert_equal(expected, actual, report)
  end
end
