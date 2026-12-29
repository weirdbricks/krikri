describe "divergence corpus" do
  it "replays 3625-native-tag-selection" do
    expected, actual, report = divergence_transcripts(3625, "native-tag-selection")
    assert_equal(expected, actual, report)
  end
end
