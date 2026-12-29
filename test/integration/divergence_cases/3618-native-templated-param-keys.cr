describe "divergence corpus" do
  it "replays 3618-native-templated-param-keys" do
    expected, actual, report = divergence_transcripts(3618, "native-templated-param-keys")
    assert_equal(expected, actual, report)
  end
end
