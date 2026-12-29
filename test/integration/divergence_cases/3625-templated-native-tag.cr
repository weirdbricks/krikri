describe "divergence corpus" do
  it "replays 3625-templated-native-tag" do
    expected, actual, report = divergence_transcripts(3625, "templated-native-tag")
    assert_equal(expected, actual, report)
  end
end
