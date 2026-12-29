describe "divergence corpus" do
  it "replays 3618-native-nonfinite-floats" do
    expected, actual, report = divergence_transcripts(3618, "native-nonfinite-floats")
    assert_equal(expected, actual, report)
  end
end
