describe "divergence corpus" do
  it "replays 3618-native-find-templated-json-string" do
    expected, actual, report = divergence_transcripts(3618, "native-find-templated-json-string")
    assert_equal(expected, actual, report)
  end
end
