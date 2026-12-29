describe "divergence corpus" do
  it "replays 3618-native-setfact-padded-span" do
    expected, actual, report = divergence_transcripts(3618, "native-setfact-padded-span")
    assert_equal(expected, actual, report)
  end
end
