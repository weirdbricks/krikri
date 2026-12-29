describe "divergence corpus" do
  it "replays 3618-native-msg-leaf-nested-braces" do
    expected, actual, report = divergence_transcripts(3618, "native-msg-leaf-nested-braces")
    assert_equal(expected, actual, report)
  end
end
