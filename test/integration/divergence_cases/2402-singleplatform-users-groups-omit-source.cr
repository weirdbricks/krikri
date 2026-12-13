describe "divergence corpus" do
  it "replays 2402-singleplatform-users-groups-omit-source" do
    expected, actual, report = divergence_transcripts(2402, "singleplatform-users-groups-omit-source")
    assert_equal(expected, actual, report)
  end
end
