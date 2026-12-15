describe "divergence corpus" do
  it "replays 2891-unsafe-native-scalar-type" do
    expected, actual, report = divergence_transcripts(2891, "unsafe-native-scalar-type")
    assert_equal(expected, actual, report)
  end
end
