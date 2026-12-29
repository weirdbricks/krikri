describe "divergence corpus" do
  it "replays 3618-native-container-blocktag-leaves" do
    expected, actual, report = divergence_transcripts(3618, "native-container-blocktag-leaves")
    assert_equal(expected, actual, report)
  end
end
