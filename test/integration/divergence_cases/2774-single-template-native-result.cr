describe "divergence corpus" do
  it "replays 2774-single-template-native-result" do
    expected, actual, report = divergence_transcripts(2774, "single-template-native-result")
    assert_equal(expected, actual, report)
  end
end
