describe "divergence corpus" do
  it "replays 3618-native-mode-lookup-sideeffect" do
    expected, actual, report = divergence_transcripts(3618, "native-mode-lookup-sideeffect")
    assert_equal(expected, actual, report)
  end
end
